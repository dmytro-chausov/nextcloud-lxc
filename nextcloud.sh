#!/usr/bin/env bash
# =============================================================================
#  Nextcloud LXC for Proxmox VE
#  Creates an unprivileged Ubuntu 26.04 LXC and installs:
#    Nextcloud (latest or pinned) + Apache + PHP 8.5 + PostgreSQL + Redis + APCu
#    optional: Imaginary (fast previews, Docker, bound to 127.0.0.1)
#    optional: OnlyOffice Document Server (Docker) + Nextcloud ONLYOFFICE app
#
#  Run on the Proxmox host as root:
#    bash -c "$(curl -fsSL https://raw.githubusercontent.com/dmytro-chausov/nextcloud-lxc/main/nextcloud.sh)"
#
#  The script always asks every question (whiptail). Variables below only
#  pre-fill the answers, e.g.:
#    CTID=201 NC_DOMAIN=cloud.example.com bash nextcloud.sh
#
#  Author:  Dmytro Chausov  https://github.com/dmytro-chausov
#  License: MIT  (SPDX-License-Identifier: MIT)
#  Copyright (c) 2026 Dmytro Chausov
# =============================================================================
set -Eeuo pipefail

SCRIPT_VERSION="1.0.0"
AUTHOR="Dmytro Chausov"
GITHUB_USER="dmytro-chausov"
REPO_URL="https://github.com/${GITHUB_USER}/nextcloud-lxc"
DONATE_URL="https://paypal.me/dmytrochausov"   # PayPal.me link for "buy me a coffee"
APP="Nextcloud"

# ---------- defaults (override via environment) ------------------------------
: "${CTID:=}"
: "${CT_HOSTNAME:=nextcloud}"
: "${CT_CORES:=4}"
: "${CT_RAM:=4096}"          # MiB
: "${CT_SWAP:=1024}"         # MiB
: "${CT_DISK:=16}"           # GiB, system disk
: "${CT_STORAGE:=}"          # rootfs storage (auto: first with 'rootdir')
: "${DATA_STORAGE:=}"        # data volume storage (default: same as CT_STORAGE)
: "${DATA_SIZE:=100}"        # GiB
: "${DATA_PATH:=/mnt/nextcloud-data}"
: "${CT_BRIDGE:=vmbr0}"
: "${CT_IP:=dhcp}"           # dhcp or CIDR, e.g. 192.168.1.50/24
: "${CT_GW:=}"               # required when CT_IP is static
: "${CT_DNS:=}"              # optional nameserver
: "${CT_TZ:=host}"           # Proxmox: 'host' = same as host
: "${NC_VERSION:=latest}"    # 'latest' or e.g. 35.0.3
: "${NC_DOMAIN:=}"           # public domain, e.g. cloud.example.com
: "${NC_PROXY_IP:=}"         # reverse proxy IP (NPM, Traefik, ...)
: "${NC_ADMIN_USER:=admin}"
: "${NC_ADMIN_PASS:=}"       # empty = generate
: "${NC_PHONE_REGION:=}"     # ISO 3166-1, e.g. GB, DE, UA
: "${NC_UPLOAD_MAX:=16G}"
: "${NC_PHP_MEMORY:=1G}"     # PHP memory_limit (e.g. 512M, 1G, 2G)
: "${NC_LANGUAGE:=}"         # Nextcloud default language: en, uk, de, pl, fr, ... (empty = installer language)
MODE="" NC_LANG_PICK=""      # wizard state
: "${IMAGINARY_MODE:=}"       # local (Docker in this LXC) | external | none
: "${IMAGINARY_URL:=}"        # for external, e.g. http://192.168.1.10:9000
: "${INSTALL_IMAGINARY:=yes}" # legacy: yes = local, no = none (used if IMAGINARY_MODE is empty)
: "${INSTALL_ONLYOFFICE:=yes}" # OnlyOffice Document Server in this LXC (Docker)
: "${OO_IMAGE:=thomisus/onlyoffice-documentserver-unlimited:latest}"
: "${OO_DOMAIN:=}"           # public domain for OnlyOffice, e.g. office.example.com
: "${OO_PORT:=8080}"         # port on the LXC IP that your reverse proxy forwards to
: "${OO_JWT_SECRET:=}"       # empty = generate
# JWT header: NOT the standard "Authorization" - reverse proxies (NPM access lists, basic auth, SSO)
# and web servers often rewrite or drop it, which breaks the signed requests between OnlyOffice and Nextcloud
: "${OO_JWT_HEADER:=AuthorizationJwt}"
: "${INSTALL_FFMPEG:=yes}"   # video thumbnails
: "${CT_AUTOLOGIN:=yes}"     # Proxmox console logs in as root without a password (like community-scripts)
: "${INSTALL_LOGCLEAR:=yes}" # "Clear log" button on Administration settings -> Logging
: "${CT_TAGS:=nextcloud;cloud;ubuntu;postgresql}"  # Proxmox tags, separated by ;

# ---------- UI helpers --------------------------------------------------------
RD=$'\e[01;31m'; GN=$'\e[1;92m'; DM=$'\e[2m'; MG=$'\e[1;38;5;213m'; YW=$'\e[33m'; BL=$'\e[36m'; BD=$'\e[1m'; CL=$'\e[m'
msg_info()  { printf ' %s⏳%s  %s...\n' "$YW" "$CL" "$1"; }
msg_ok()    { printf ' %s✔%s  %s\n' "$GN" "$CL" "$1"; }
msg_warn()  { printf ' %s⚠%s  %s\n' "$YW" "$CL" "$1"; }
msg_error() { printf ' %s✖%s  %s\n' "$RD" "$CL" "$1" >&2; }

trap 'msg_error "$(t failed_line "$LINENO" "$BASH_COMMAND")"' ERR
trap 'trap - ERR; echo; msg_warn "$(t cancelled)"; exit 130' INT

# ---------- languages ---------------------------------------------------------
# Strings are printf formats: %s = argument, \n = new line.
# To add a language: copy I18N_en, translate it and add it to choose_language().
# (dictionaries are used through a nameref in t(), so shellcheck cannot see it)
# shellcheck disable=SC2034

declare -A I18N_en=(
  [lang_title]="Language"
  [lang_text]="Choose the installer language:"
  [b_yes]="Yes" [b_no]="No" [b_ok]="OK" [b_cancel]="Cancel"
  [h_sub]="LXC installer for Proxmox VE"
  [cancelled]="Cancelled - nothing was created"
  [failed_line]="Failed at line %s: %s"
  [mode_title]="Installation type"
  [mode_text]="Choose installation type:"
  [mode_default]="Default settings  (CTID %s, %s CPU, %s MiB, %s, DHCP)"
  [mode_custom]="Custom settings   (container, storage, network, versions...)"
  [t_container]="Container" [t_data]="Data volume" [t_network]="Network"
  [t_video]="Video thumbnails" [t_summary]="Summary"
  [t_imaginary_menu]="Imaginary (fast previews)"
  [t_sys_storage]="System disk storage" [t_data_storage]="Data volume storage"
  [select_storage]="Select storage:" [storage_free]="%-8s free %s GiB"
  [q_ctid]="Container ID:" [q_hostname]="Hostname:" [q_cores]="CPU cores:"
  [q_ram]="RAM (MiB):" [q_swap]="Swap (MiB):" [q_disk]="System disk size (GiB):"
  [q_data_size]="Data volume size (GiB):" [q_data_path]="Mount path for data inside the container:"
  [q_tags]="Proxmox tags, separated by ';':" [q_bridge]="Bridge:"
  [q_ip]="IPv4: 'dhcp' or CIDR (e.g. 192.168.1.50/24):" [q_gw]="Gateway:"
  [q_dns]="DNS server (empty = same as host):"
  [q_version]="Nextcloud version ('latest' or e.g. 35.0.3):"
  [q_admin_pass]="Admin password (empty = generate):"
  [q_phone]="Default phone region (GB, DE, UA...), empty = skip:"
  [q_upload]="PHP upload limit per request (e.g. 16G):"
  [q_ffmpeg]="Install ffmpeg for video thumbnails?"
  [q_domain]="Public domain (e.g. cloud.example.com), empty = LAN only:"
  [q_proxy]="Reverse proxy IP, empty = none:"
  [q_admin_user]="Admin username:"
  [im_text]="How should previews be generated?"
  [im_local]="Install Imaginary here (Docker in this LXC, 127.0.0.1)"
  [im_external]="Use an existing Imaginary (enter its URL)"
  [im_none]="No Imaginary (built-in PHP previews)"
  [q_im_url]="URL of the existing Imaginary (e.g. http://192.168.1.10:9000):"
  [q_oo]="Install OnlyOffice Document Server?\n\nRuns in Docker inside this LXC and is connected to Nextcloud.\nNeeds about 2-3 GB RAM and ~5 GB disk."
  [q_oo_domain]="Public domain for OnlyOffice (e.g. office.example.com).\nEmpty = http://<LXC-IP>:%s (LAN only):"
  [q_oo_image]="Docker image:"
  [q_oo_port]="Port on the LXC for OnlyOffice (reverse proxy target):"
  [none]="none"
  [sum_ct]="CTID %s (%s), %s CPU, %s MiB RAM"
  [sum_disks]="System: %s %s GiB   Data: %s %s GiB -> %s"
  [sum_net]="Network: %s, %s"
  [sum_nc]="Nextcloud %s, domain: %s, proxy: %s"
  [sum_admin]="Admin: %s"
  [sum_im]="Imaginary: %s, ffmpeg: %s"
  [sum_oo]="OnlyOffice: %s"
  [sum_auto]="(RAM/disk are raised automatically if OnlyOffice needs more)"
  [sum_q]="Create the container now?"
  [e_no_storage]="No active storage with content '%s'"
  [e_root]="Run as root on the Proxmox host"
  [e_notpve]="This is not a Proxmox VE host"
  [e_nopct]="'pct' not found"
  [e_ctid]="Invalid CTID: %s"
  [e_num]="%s must be a number (got '%s')"
  [e_inuse]="ID %s is already in use"
  [e_cidr]="IP must be CIDR, e.g. 192.168.1.50/24"
  [e_gw]="Gateway is required for a static IP"
  [e_version]="Invalid version: %s"
  [e_im_url]="Imaginary URL must look like http://192.168.1.10:9000 (got '%s')"
  [e_im_mode]="IMAGINARY_MODE must be local, external or none"
  [e_oo_domain]="Invalid OnlyOffice domain: %s"
  [e_oo_port]="Invalid OnlyOffice port: %s (not 80 or 9000)"
  [w_oo_ram]="OnlyOffice needs more memory: RAM raised from %s to %s MiB"
  [w_oo_disk]="OnlyOffice image is large: system disk raised from %s to %s GiB"
  [i_tpl_update]="Updating template list"
  [e_tpl_storage]="No storage for templates (vztmpl)"
  [e_tpl_notfound]="Ubuntu 26.04 template not found (pveam available)"
  [i_tpl_download]="Downloading %s"
  [ok_tpl]="Template: %s"
  [i_create]="Creating LXC %s"
  [ok_created]="LXC %s created"
  [i_start]="Starting LXC %s"
  [ok_net]="Network is up"
  [e_net]="No network in the container after 60s"
  [i_install]="Installing inside the container (5-15 min)"
  [e_install]="Installation inside LXC %s failed (see the output above)"
  [hint_destroy]="To remove the unfinished container:"
  [ok_installed]="Nextcloud installed"
  [ok_notes]="Proxmox notes set"
  [ok_occ]="Nextcloud responds (occ status)"
  [w_occ]="occ status did not confirm a running instance"
  [ok_web]="Web server answers /status.php"
  [w_web]="Web server did not answer /status.php"
  [ok_im]="Imaginary answers at %s (%s)"
  [w_im_local]="Imaginary does not answer (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="External Imaginary %s does not answer from this LXC"
  [ok_oo]="OnlyOffice is healthy on port %s"
  [ok_oo_conn]="Nextcloud is connected to OnlyOffice"
  [w_oo_conn]="Nextcloud is not connected to OnlyOffice yet (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice is not healthy yet (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="Nextcloud is ready!"
  [f_lan]="URL (LAN):"
  [f_public]="URL (public):"
  [f_proxy_hint]="(point your reverse proxy to http://%s:80)"
  [f_oo_hint]="(point your reverse proxy to http://%s:%s, enable WebSockets)"
  [f_admin_user]="Admin user:"
  [f_admin_pass]="Admin pass:"
  [f_creds]="Credentials are saved in the container:"
  [L_locale]="System language (locale)" [L_upgrade]="System upgrade"
  [L_pkgs]="Packages: Apache, PHP, PostgreSQL, Redis"
  [L_php]="PHP %s settings" [L_db]="PostgreSQL database"
  [L_dl]="Downloading Nextcloud %s" [L_apache]="Apache web server"
  [L_ncinst]="Installing Nextcloud" [L_cfg]="Configuration"
  [L_cron]="Background jobs (cron)" [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Previews via Imaginary: %s (%s)"
  [W_im_local]="Imaginary does not answer /health yet - check: docker logs imaginary"
  [W_im_ext]="%s does not answer /health - check that it runs and allows this LXC (port/firewall)"
  [L_oo]="OnlyOffice Document Server (%s, port %s) - first start takes a few minutes"
  [W_oo_health]="OnlyOffice is not healthy yet - check: docker logs onlyoffice"
  [L_oo_app]="Nextcloud ONLYOFFICE app"
  [L_oo_conn]="ONLYOFFICE connected to Nextcloud"
  [W_oo_proxy]="ONLYOFFICE not connected yet - set up the proxy for %s, then: occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE not connected yet - wait a few minutes, then: occ onlyoffice:documentserver --check"
  [W_oo_app]="Could not install the ONLYOFFICE app from the app store - install it later in Apps"
  [L_dbmaint]="Database maintenance"
  [L_upgrades]="Automatic security updates"
  [E_sha]="SHA256 mismatch for %s"
  [L_oo_wait]="Waiting for OnlyOffice to start (first start takes a few minutes)"
  [L_oo_check]="Checking the Nextcloud - OnlyOffice connection"
  [L_finish]="Saving credentials and cleaning up"
  [L_logclear]="Installing the Clear Log app (log clear button)"
  [E_step]="Step failed. Last lines of %s:"
  [f_log]="Installation log:"
  [t_nc_lang]="Nextcloud language"
  [q_nc_lang]="Default language of the Nextcloud interface\n(users can still change it in their personal settings):"
  [nc_lang_other]="Other (enter a language code)"
  [q_nc_lang_code]="Nextcloud language code (e.g. it, nl, pt_BR, zh_CN):"
  [sum_lang]="Nextcloud language: %s"
  [e_lang]="Invalid language code: %s"
  [f_donate]="Like it? Buy me a coffee:"
  [b_back]="Back"
  [b_create]="Create"
  [q_php_mem]="PHP memory limit per request (memory_limit, e.g. 512M, 1G, 2G):"
  [sum_php_mem]="PHP memory_limit: %s"
  [e_php_mem]="Invalid PHP memory value: %s (use e.g. 512M or 2G)"
)

# shellcheck disable=SC2034
declare -A I18N_ru=(
  [lang_title]="Язык"
  [lang_text]="Выберите язык установщика:"
  [b_yes]="Да" [b_no]="Нет" [b_ok]="OK" [b_cancel]="Отмена"
  [h_sub]="Установщик LXC для Proxmox VE"
  [cancelled]="Отменено - ничего не создано"
  [failed_line]="Ошибка в строке %s: %s"
  [mode_title]="Тип установки"
  [mode_text]="Выберите тип установки:"
  [mode_default]="По умолчанию  (CTID %s, %s CPU, %s МиБ, %s, DHCP)"
  [mode_custom]="Свои настройки (контейнер, хранилища, сеть, версии...)"
  [t_container]="Контейнер" [t_data]="Том данных" [t_network]="Сеть"
  [t_video]="Миниатюры видео" [t_summary]="Итог"
  [t_imaginary_menu]="Imaginary (быстрые превью)"
  [t_sys_storage]="Хранилище системного диска" [t_data_storage]="Хранилище тома данных"
  [select_storage]="Выберите хранилище:" [storage_free]="%-8s свободно %s ГиБ"
  [q_ctid]="ID контейнера:" [q_hostname]="Имя хоста:" [q_cores]="Ядер CPU:"
  [q_ram]="ОЗУ (МиБ):" [q_swap]="Swap (МиБ):" [q_disk]="Размер системного диска (ГиБ):"
  [q_data_size]="Размер тома данных (ГиБ):" [q_data_path]="Путь к данным внутри контейнера:"
  [q_tags]="Теги Proxmox через ';':" [q_bridge]="Сетевой мост:"
  [q_ip]="IPv4: 'dhcp' или CIDR (например 192.168.1.50/24):" [q_gw]="Шлюз:"
  [q_dns]="DNS-сервер (пусто = как на хосте):"
  [q_version]="Версия Nextcloud ('latest' или например 35.0.3):"
  [q_admin_pass]="Пароль администратора (пусто = сгенерировать):"
  [q_phone]="Регион телефонов (GB, DE, UA...), пусто = пропустить:"
  [q_upload]="Лимит загрузки PHP на запрос (например 16G):"
  [q_ffmpeg]="Установить ffmpeg для миниатюр видео?"
  [q_domain]="Публичный домен (например cloud.example.com), пусто = только локальная сеть:"
  [q_proxy]="IP обратного прокси, пусто = нет:"
  [q_admin_user]="Имя администратора:"
  [im_text]="Как создавать превью?"
  [im_local]="Установить Imaginary здесь (Docker в этом LXC, 127.0.0.1)"
  [im_external]="Использовать готовый Imaginary (указать адрес)"
  [im_none]="Без Imaginary (встроенные превью PHP)"
  [q_im_url]="Адрес готового Imaginary (например http://192.168.1.10:9000):"
  [q_oo]="Установить OnlyOffice Document Server?\n\nРаботает в Docker внутри этого LXC и подключается к Nextcloud.\nНужно около 2-3 ГБ ОЗУ и ~5 ГБ диска."
  [q_oo_domain]="Публичный домен для OnlyOffice (например office.example.com).\nПусто = http://<IP-LXC>:%s (только локальная сеть):"
  [q_oo_image]="Образ Docker:"
  [q_oo_port]="Порт OnlyOffice на LXC (куда смотрит прокси):"
  [none]="нет"
  [sum_ct]="CTID %s (%s), %s CPU, %s МиБ ОЗУ"
  [sum_disks]="Система: %s %s ГиБ   Данные: %s %s ГиБ -> %s"
  [sum_net]="Сеть: %s, %s"
  [sum_nc]="Nextcloud %s, домен: %s, прокси: %s"
  [sum_admin]="Администратор: %s"
  [sum_im]="Imaginary: %s, ffmpeg: %s"
  [sum_oo]="OnlyOffice: %s"
  [sum_auto]="(ОЗУ и диск будут увеличены автоматически, если OnlyOffice нужно больше)"
  [sum_q]="Создать контейнер?"
  [e_no_storage]="Нет активного хранилища с типом '%s'"
  [e_root]="Запустите от root на хосте Proxmox"
  [e_notpve]="Это не хост Proxmox VE"
  [e_nopct]="Команда 'pct' не найдена"
  [e_ctid]="Неверный CTID: %s"
  [e_num]="%s должно быть числом (получено '%s')"
  [e_inuse]="ID %s уже занят"
  [e_cidr]="IP нужно указать в формате CIDR, например 192.168.1.50/24"
  [e_gw]="Для статического IP нужен шлюз"
  [e_version]="Неверная версия: %s"
  [e_im_url]="Адрес Imaginary должен быть вида http://192.168.1.10:9000 (получено '%s')"
  [e_im_mode]="IMAGINARY_MODE должен быть local, external или none"
  [e_oo_domain]="Неверный домен OnlyOffice: %s"
  [e_oo_port]="Неверный порт OnlyOffice: %s (нельзя 80 и 9000)"
  [w_oo_ram]="OnlyOffice нужно больше памяти: ОЗУ увеличено с %s до %s МиБ"
  [w_oo_disk]="Образ OnlyOffice большой: системный диск увеличен с %s до %s ГиБ"
  [i_tpl_update]="Обновление списка шаблонов"
  [e_tpl_storage]="Нет хранилища для шаблонов (vztmpl)"
  [e_tpl_notfound]="Шаблон Ubuntu 26.04 не найден (pveam available)"
  [i_tpl_download]="Загрузка %s"
  [ok_tpl]="Шаблон: %s"
  [i_create]="Создание LXC %s"
  [ok_created]="LXC %s создан"
  [i_start]="Запуск LXC %s"
  [ok_net]="Сеть работает"
  [e_net]="В контейнере нет сети после 60 секунд"
  [i_install]="Установка внутри контейнера (5-15 мин)"
  [e_install]="Установка внутри LXC %s завершилась ошибкой (см. вывод выше)"
  [hint_destroy]="Удалить недоделанный контейнер:"
  [ok_installed]="Nextcloud установлен"
  [ok_notes]="Примечания Proxmox заполнены"
  [ok_occ]="Nextcloud отвечает (occ status)"
  [w_occ]="occ status не подтвердил работу Nextcloud"
  [ok_web]="Веб-сервер отвечает на /status.php"
  [w_web]="Веб-сервер не ответил на /status.php"
  [ok_im]="Imaginary отвечает по адресу %s (%s)"
  [w_im_local]="Imaginary не отвечает (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="Внешний Imaginary %s не отвечает из этого LXC"
  [ok_oo]="OnlyOffice работает на порту %s"
  [ok_oo_conn]="Nextcloud подключён к OnlyOffice"
  [w_oo_conn]="Nextcloud пока не подключён к OnlyOffice (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice ещё не готов (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="Nextcloud готов!"
  [f_lan]="Адрес (LAN):"
  [f_public]="Адрес (интернет):"
  [f_proxy_hint]="(настройте прокси на http://%s:80)"
  [f_oo_hint]="(настройте прокси на http://%s:%s, включите WebSockets)"
  [f_admin_user]="Администратор:"
  [f_admin_pass]="Пароль:"
  [f_creds]="Учётные данные сохранены в контейнере:"
  [L_locale]="Язык системы (локаль)" [L_upgrade]="Обновление системы"
  [L_pkgs]="Пакеты: Apache, PHP, PostgreSQL, Redis"
  [L_php]="Настройки PHP %s" [L_db]="База данных PostgreSQL"
  [L_dl]="Загрузка Nextcloud %s" [L_apache]="Веб-сервер Apache"
  [L_ncinst]="Установка Nextcloud" [L_cfg]="Настройка"
  [L_cron]="Фоновые задачи (cron)" [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Превью через Imaginary: %s (%s)"
  [W_im_local]="Imaginary пока не отвечает на /health - проверьте: docker logs imaginary"
  [W_im_ext]="%s не отвечает на /health - проверьте, что он запущен и пускает этот LXC (порт/файрвол)"
  [L_oo]="OnlyOffice Document Server (%s, порт %s) - первый запуск занимает несколько минут"
  [W_oo_health]="OnlyOffice ещё не готов - проверьте: docker logs onlyoffice"
  [L_oo_app]="Приложение ONLYOFFICE в Nextcloud"
  [L_oo_conn]="ONLYOFFICE подключён к Nextcloud"
  [W_oo_proxy]="ONLYOFFICE пока не подключён - настройте прокси для %s, затем: occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE пока не подключён - подождите несколько минут, затем: occ onlyoffice:documentserver --check"
  [W_oo_app]="Не удалось установить приложение ONLYOFFICE из магазина - установите позже в разделе Приложения"
  [L_dbmaint]="Обслуживание базы данных"
  [L_upgrades]="Автоматические обновления безопасности"
  [E_sha]="Не совпала контрольная сумма SHA256 для %s"
  [L_oo_wait]="Ожидание запуска OnlyOffice (первый запуск занимает несколько минут)"
  [L_oo_check]="Проверка связи Nextcloud - OnlyOffice"
  [L_finish]="Сохранение учётных данных и очистка"
  [L_logclear]="Установка приложения Clear Log (кнопка очистки журнала)"
  [E_step]="Шаг завершился ошибкой. Последние строки %s:"
  [f_log]="Журнал установки:"
  [t_nc_lang]="Язык Nextcloud"
  [q_nc_lang]="Язык интерфейса Nextcloud по умолчанию\n(каждый пользователь может сменить его в личных настройках):"
  [nc_lang_other]="Другой (ввести код языка)"
  [q_nc_lang_code]="Код языка Nextcloud (например it, nl, pt_BR, zh_CN):"
  [sum_lang]="Язык Nextcloud: %s"
  [e_lang]="Неверный код языка: %s"
  [f_donate]="Понравилось? Угостите кофе:"
  [b_back]="Назад"
  [b_create]="Создать"
  [q_php_mem]="Лимит памяти PHP на запрос (memory_limit, например 512M, 1G, 2G):"
  [sum_php_mem]="PHP memory_limit: %s"
  [e_php_mem]="Неверное значение памяти PHP: %s (например 512M или 2G)"
)

# shellcheck disable=SC2034
declare -A I18N_uk=(
  [lang_title]="Мова"
  [lang_text]="Оберіть мову встановлювача:"
  [b_yes]="Так" [b_no]="Ні" [b_ok]="OK" [b_cancel]="Скасувати"
  [h_sub]="Встановлювач LXC для Proxmox VE"
  [cancelled]="Скасовано - нічого не створено"
  [failed_line]="Помилка в рядку %s: %s"
  [mode_title]="Тип встановлення"
  [mode_text]="Оберіть тип встановлення:"
  [mode_default]="За замовчуванням (CTID %s, %s CPU, %s МіБ, %s, DHCP)"
  [mode_custom]="Власні налаштування (контейнер, сховища, мережа, версії...)"
  [t_container]="Контейнер" [t_data]="Том даних" [t_network]="Мережа"
  [t_video]="Мініатюри відео" [t_summary]="Підсумок"
  [t_imaginary_menu]="Imaginary (швидкі прев'ю)"
  [t_sys_storage]="Сховище системного диска" [t_data_storage]="Сховище тому даних"
  [select_storage]="Оберіть сховище:" [storage_free]="%-8s вільно %s ГіБ"
  [q_ctid]="ID контейнера:" [q_hostname]="Ім'я хоста:" [q_cores]="Ядер CPU:"
  [q_ram]="ОЗП (МіБ):" [q_swap]="Swap (МіБ):" [q_disk]="Розмір системного диска (ГіБ):"
  [q_data_size]="Розмір тому даних (ГіБ):" [q_data_path]="Шлях до даних усередині контейнера:"
  [q_tags]="Теги Proxmox через ';':" [q_bridge]="Мережевий міст:"
  [q_ip]="IPv4: 'dhcp' або CIDR (наприклад 192.168.1.50/24):" [q_gw]="Шлюз:"
  [q_dns]="DNS-сервер (порожньо = як на хості):"
  [q_version]="Версія Nextcloud ('latest' або наприклад 35.0.3):"
  [q_admin_pass]="Пароль адміністратора (порожньо = згенерувати):"
  [q_phone]="Регіон телефонів (GB, DE, UA...), порожньо = пропустити:"
  [q_upload]="Ліміт завантаження PHP на запит (наприклад 16G):"
  [q_ffmpeg]="Встановити ffmpeg для мініатюр відео?"
  [q_domain]="Публічний домен (наприклад cloud.example.com), порожньо = лише локальна мережа:"
  [q_proxy]="IP зворотного проксі, порожньо = немає:"
  [q_admin_user]="Ім'я адміністратора:"
  [im_text]="Як створювати прев'ю?"
  [im_local]="Встановити Imaginary тут (Docker у цьому LXC, 127.0.0.1)"
  [im_external]="Використати наявний Imaginary (вказати адресу)"
  [im_none]="Без Imaginary (вбудовані прев'ю PHP)"
  [q_im_url]="Адреса наявного Imaginary (наприклад http://192.168.1.10:9000):"
  [q_oo]="Встановити OnlyOffice Document Server?\n\nПрацює в Docker усередині цього LXC і підключається до Nextcloud.\nПотрібно близько 2-3 ГБ ОЗП і ~5 ГБ диска."
  [q_oo_domain]="Публічний домен для OnlyOffice (наприклад office.example.com).\nПорожньо = http://<IP-LXC>:%s (лише локальна мережа):"
  [q_oo_image]="Образ Docker:"
  [q_oo_port]="Порт OnlyOffice на LXC (куди дивиться проксі):"
  [none]="немає"
  [sum_ct]="CTID %s (%s), %s CPU, %s МіБ ОЗП"
  [sum_disks]="Система: %s %s ГіБ   Дані: %s %s ГіБ -> %s"
  [sum_net]="Мережа: %s, %s"
  [sum_nc]="Nextcloud %s, домен: %s, проксі: %s"
  [sum_admin]="Адміністратор: %s"
  [sum_im]="Imaginary: %s, ffmpeg: %s"
  [sum_oo]="OnlyOffice: %s"
  [sum_auto]="(ОЗП і диск буде збільшено автоматично, якщо OnlyOffice потрібно більше)"
  [sum_q]="Створити контейнер?"
  [e_no_storage]="Немає активного сховища з типом '%s'"
  [e_root]="Запустіть від root на хості Proxmox"
  [e_notpve]="Це не хост Proxmox VE"
  [e_nopct]="Команду 'pct' не знайдено"
  [e_ctid]="Невірний CTID: %s"
  [e_num]="%s має бути числом (отримано '%s')"
  [e_inuse]="ID %s вже зайнятий"
  [e_cidr]="IP потрібно вказати у форматі CIDR, наприклад 192.168.1.50/24"
  [e_gw]="Для статичного IP потрібен шлюз"
  [e_version]="Невірна версія: %s"
  [e_im_url]="Адреса Imaginary має бути вигляду http://192.168.1.10:9000 (отримано '%s')"
  [e_im_mode]="IMAGINARY_MODE має бути local, external або none"
  [e_oo_domain]="Невірний домен OnlyOffice: %s"
  [e_oo_port]="Невірний порт OnlyOffice: %s (не можна 80 і 9000)"
  [w_oo_ram]="OnlyOffice потрібно більше пам'яті: ОЗП збільшено з %s до %s МіБ"
  [w_oo_disk]="Образ OnlyOffice великий: системний диск збільшено з %s до %s ГіБ"
  [i_tpl_update]="Оновлення списку шаблонів"
  [e_tpl_storage]="Немає сховища для шаблонів (vztmpl)"
  [e_tpl_notfound]="Шаблон Ubuntu 26.04 не знайдено (pveam available)"
  [i_tpl_download]="Завантаження %s"
  [ok_tpl]="Шаблон: %s"
  [i_create]="Створення LXC %s"
  [ok_created]="LXC %s створено"
  [i_start]="Запуск LXC %s"
  [ok_net]="Мережа працює"
  [e_net]="У контейнері немає мережі після 60 секунд"
  [i_install]="Встановлення всередині контейнера (5-15 хв)"
  [e_install]="Встановлення всередині LXC %s завершилося помилкою (див. вивід вище)"
  [hint_destroy]="Видалити незавершений контейнер:"
  [ok_installed]="Nextcloud встановлено"
  [ok_notes]="Нотатки Proxmox заповнено"
  [ok_occ]="Nextcloud відповідає (occ status)"
  [w_occ]="occ status не підтвердив роботу Nextcloud"
  [ok_web]="Вебсервер відповідає на /status.php"
  [w_web]="Вебсервер не відповів на /status.php"
  [ok_im]="Imaginary відповідає за адресою %s (%s)"
  [w_im_local]="Imaginary не відповідає (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="Зовнішній Imaginary %s не відповідає з цього LXC"
  [ok_oo]="OnlyOffice працює на порту %s"
  [ok_oo_conn]="Nextcloud підключено до OnlyOffice"
  [w_oo_conn]="Nextcloud ще не підключено до OnlyOffice (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice ще не готовий (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="Nextcloud готовий!"
  [f_lan]="Адреса (LAN):"
  [f_public]="Адреса (інтернет):"
  [f_proxy_hint]="(налаштуйте проксі на http://%s:80)"
  [f_oo_hint]="(налаштуйте проксі на http://%s:%s, увімкніть WebSockets)"
  [f_admin_user]="Адміністратор:"
  [f_admin_pass]="Пароль:"
  [f_creds]="Облікові дані збережено в контейнері:"
  [L_locale]="Мова системи (локаль)" [L_upgrade]="Оновлення системи"
  [L_pkgs]="Пакети: Apache, PHP, PostgreSQL, Redis"
  [L_php]="Налаштування PHP %s" [L_db]="База даних PostgreSQL"
  [L_dl]="Завантаження Nextcloud %s" [L_apache]="Вебсервер Apache"
  [L_ncinst]="Встановлення Nextcloud" [L_cfg]="Налаштування"
  [L_cron]="Фонові завдання (cron)" [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Прев'ю через Imaginary: %s (%s)"
  [W_im_local]="Imaginary ще не відповідає на /health - перевірте: docker logs imaginary"
  [W_im_ext]="%s не відповідає на /health - перевірте, що він запущений і пускає цей LXC (порт/фаєрвол)"
  [L_oo]="OnlyOffice Document Server (%s, порт %s) - перший запуск триває кілька хвилин"
  [W_oo_health]="OnlyOffice ще не готовий - перевірте: docker logs onlyoffice"
  [L_oo_app]="Застосунок ONLYOFFICE у Nextcloud"
  [L_oo_conn]="ONLYOFFICE підключено до Nextcloud"
  [W_oo_proxy]="ONLYOFFICE ще не підключено - налаштуйте проксі для %s, потім: occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE ще не підключено - зачекайте кілька хвилин, потім: occ onlyoffice:documentserver --check"
  [W_oo_app]="Не вдалося встановити застосунок ONLYOFFICE з магазину - встановіть пізніше в розділі Застосунки"
  [L_dbmaint]="Обслуговування бази даних"
  [L_upgrades]="Автоматичні оновлення безпеки"
  [E_sha]="Не збіглася контрольна сума SHA256 для %s"
  [L_oo_wait]="Очікування запуску OnlyOffice (перший запуск триває кілька хвилин)"
  [L_oo_check]="Перевірка зв'язку Nextcloud - OnlyOffice"
  [L_finish]="Збереження облікових даних і очищення"
  [L_logclear]="Встановлення застосунку Clear Log (кнопка очищення журналу)"
  [E_step]="Крок завершився помилкою. Останні рядки %s:"
  [f_log]="Журнал встановлення:"
  [t_nc_lang]="Мова Nextcloud"
  [q_nc_lang]="Мова інтерфейсу Nextcloud за замовчуванням\n(кожен користувач може змінити її в особистих налаштуваннях):"
  [nc_lang_other]="Інша (ввести код мови)"
  [q_nc_lang_code]="Код мови Nextcloud (наприклад it, nl, pt_BR, zh_CN):"
  [sum_lang]="Мова Nextcloud: %s"
  [e_lang]="Невірний код мови: %s"
  [f_donate]="Сподобалось? Пригостіть кавою:"
  [b_back]="Назад"
  [b_create]="Створити"
  [q_php_mem]="Ліміт пам'яті PHP на запит (memory_limit, наприклад 512M, 1G, 2G):"
  [sum_php_mem]="PHP memory_limit: %s"
  [e_php_mem]="Невірне значення пам'яті PHP: %s (наприклад 512M або 2G)"
)

# shellcheck disable=SC2034
declare -A I18N_de=(
  [lang_title]="Sprache"
  [lang_text]="Sprache des Installers wählen:"
  [b_yes]="Ja" [b_no]="Nein" [b_ok]="OK" [b_cancel]="Abbrechen"
  [h_sub]="LXC-Installer für Proxmox VE"
  [cancelled]="Abgebrochen - es wurde nichts erstellt"
  [failed_line]="Fehler in Zeile %s: %s"
  [mode_title]="Installationsart"
  [mode_text]="Installationsart wählen:"
  [mode_default]="Standard  (CTID %s, %s CPU, %s MiB, %s, DHCP)"
  [mode_custom]="Benutzerdefiniert (Container, Speicher, Netzwerk, Versionen...)"
  [t_container]="Container" [t_data]="Datenvolume" [t_network]="Netzwerk"
  [t_video]="Video-Vorschaubilder" [t_summary]="Zusammenfassung"
  [t_imaginary_menu]="Imaginary (schnelle Vorschauen)"
  [t_sys_storage]="Speicher für Systemdisk" [t_data_storage]="Speicher für Datenvolume"
  [select_storage]="Speicher wählen:" [storage_free]="%-8s frei %s GiB"
  [q_ctid]="Container-ID:" [q_hostname]="Hostname:" [q_cores]="CPU-Kerne:"
  [q_ram]="RAM (MiB):" [q_swap]="Swap (MiB):" [q_disk]="Größe der Systemdisk (GiB):"
  [q_data_size]="Größe des Datenvolumes (GiB):" [q_data_path]="Pfad für Daten im Container:"
  [q_tags]="Proxmox-Tags, getrennt durch ';':" [q_bridge]="Bridge:"
  [q_ip]="IPv4: 'dhcp' oder CIDR (z. B. 192.168.1.50/24):" [q_gw]="Gateway:"
  [q_dns]="DNS-Server (leer = wie Host):"
  [q_version]="Nextcloud-Version ('latest' oder z. B. 35.0.3):"
  [q_admin_pass]="Admin-Passwort (leer = generieren):"
  [q_phone]="Standard-Telefonregion (GB, DE, UA...), leer = überspringen:"
  [q_upload]="PHP-Upload-Limit pro Anfrage (z. B. 16G):"
  [q_ffmpeg]="ffmpeg für Video-Vorschaubilder installieren?"
  [q_domain]="Öffentliche Domain (z. B. cloud.example.com), leer = nur LAN:"
  [q_proxy]="IP des Reverse Proxy, leer = keiner:"
  [q_admin_user]="Admin-Benutzername:"
  [im_text]="Wie sollen Vorschauen erzeugt werden?"
  [im_local]="Imaginary hier installieren (Docker in diesem LXC, 127.0.0.1)"
  [im_external]="Vorhandenes Imaginary nutzen (URL angeben)"
  [im_none]="Kein Imaginary (eingebaute PHP-Vorschauen)"
  [q_im_url]="URL des vorhandenen Imaginary (z. B. http://192.168.1.10:9000):"
  [q_oo]="OnlyOffice Document Server installieren?\n\nLäuft in Docker in diesem LXC und wird mit Nextcloud verbunden.\nBenötigt ca. 2-3 GB RAM und ~5 GB Speicher."
  [q_oo_domain]="Öffentliche Domain für OnlyOffice (z. B. office.example.com).\nLeer = http://<LXC-IP>:%s (nur LAN):"
  [q_oo_image]="Docker-Image:"
  [q_oo_port]="Port für OnlyOffice im LXC (Ziel des Reverse Proxy):"
  [none]="keine"
  [sum_ct]="CTID %s (%s), %s CPU, %s MiB RAM"
  [sum_disks]="System: %s %s GiB   Daten: %s %s GiB -> %s"
  [sum_net]="Netzwerk: %s, %s"
  [sum_nc]="Nextcloud %s, Domain: %s, Proxy: %s"
  [sum_admin]="Admin: %s"
  [sum_im]="Imaginary: %s, ffmpeg: %s"
  [sum_oo]="OnlyOffice: %s"
  [sum_auto]="(RAM/Disk werden automatisch erhöht, falls OnlyOffice mehr braucht)"
  [sum_q]="Container jetzt erstellen?"
  [e_no_storage]="Kein aktiver Speicher mit Inhalt '%s'"
  [e_root]="Als root auf dem Proxmox-Host ausführen"
  [e_notpve]="Dies ist kein Proxmox-VE-Host"
  [e_nopct]="'pct' nicht gefunden"
  [e_ctid]="Ungültige CTID: %s"
  [e_num]="%s muss eine Zahl sein (erhalten '%s')"
  [e_inuse]="ID %s ist bereits belegt"
  [e_cidr]="IP muss im CIDR-Format sein, z. B. 192.168.1.50/24"
  [e_gw]="Für eine statische IP wird ein Gateway benötigt"
  [e_version]="Ungültige Version: %s"
  [e_im_url]="Imaginary-URL muss wie http://192.168.1.10:9000 aussehen (erhalten '%s')"
  [e_im_mode]="IMAGINARY_MODE muss local, external oder none sein"
  [e_oo_domain]="Ungültige OnlyOffice-Domain: %s"
  [e_oo_port]="Ungültiger OnlyOffice-Port: %s (nicht 80 oder 9000)"
  [w_oo_ram]="OnlyOffice braucht mehr Speicher: RAM von %s auf %s MiB erhöht"
  [w_oo_disk]="OnlyOffice-Image ist groß: Systemdisk von %s auf %s GiB erhöht"
  [i_tpl_update]="Vorlagenliste wird aktualisiert"
  [e_tpl_storage]="Kein Speicher für Vorlagen (vztmpl)"
  [e_tpl_notfound]="Ubuntu-26.04-Vorlage nicht gefunden (pveam available)"
  [i_tpl_download]="Lade %s herunter"
  [ok_tpl]="Vorlage: %s"
  [i_create]="Erstelle LXC %s"
  [ok_created]="LXC %s erstellt"
  [i_start]="Starte LXC %s"
  [ok_net]="Netzwerk ist bereit"
  [e_net]="Kein Netzwerk im Container nach 60 s"
  [i_install]="Installation im Container (5-15 Min.)"
  [e_install]="Installation im LXC %s fehlgeschlagen (siehe Ausgabe oben)"
  [hint_destroy]="Unvollständigen Container entfernen:"
  [ok_installed]="Nextcloud installiert"
  [ok_notes]="Proxmox-Notizen gesetzt"
  [ok_occ]="Nextcloud antwortet (occ status)"
  [w_occ]="occ status hat keine laufende Instanz bestätigt"
  [ok_web]="Webserver antwortet auf /status.php"
  [w_web]="Webserver hat nicht auf /status.php geantwortet"
  [ok_im]="Imaginary antwortet unter %s (%s)"
  [w_im_local]="Imaginary antwortet nicht (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="Externes Imaginary %s antwortet nicht aus diesem LXC"
  [ok_oo]="OnlyOffice läuft auf Port %s"
  [ok_oo_conn]="Nextcloud ist mit OnlyOffice verbunden"
  [w_oo_conn]="Nextcloud ist noch nicht mit OnlyOffice verbunden (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice ist noch nicht bereit (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="Nextcloud ist bereit!"
  [f_lan]="URL (LAN):"
  [f_public]="URL (öffentlich):"
  [f_proxy_hint]="(Reverse Proxy auf http://%s:80 zeigen lassen)"
  [f_oo_hint]="(Reverse Proxy auf http://%s:%s zeigen lassen, WebSockets aktivieren)"
  [f_admin_user]="Admin-Benutzer:"
  [f_admin_pass]="Admin-Passwort:"
  [f_creds]="Zugangsdaten sind im Container gespeichert:"
  [L_locale]="Systemsprache (Locale)" [L_upgrade]="Systemaktualisierung"
  [L_pkgs]="Pakete: Apache, PHP, PostgreSQL, Redis"
  [L_php]="PHP-%s-Einstellungen" [L_db]="PostgreSQL-Datenbank"
  [L_dl]="Lade Nextcloud %s herunter" [L_apache]="Apache-Webserver"
  [L_ncinst]="Installiere Nextcloud" [L_cfg]="Konfiguration"
  [L_cron]="Hintergrundjobs (cron)" [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Vorschauen über Imaginary: %s (%s)"
  [W_im_local]="Imaginary antwortet noch nicht auf /health - prüfen: docker logs imaginary"
  [W_im_ext]="%s antwortet nicht auf /health - prüfen, ob es läuft und diesen LXC zulässt (Port/Firewall)"
  [L_oo]="OnlyOffice Document Server (%s, Port %s) - der erste Start dauert einige Minuten"
  [W_oo_health]="OnlyOffice ist noch nicht bereit - prüfen: docker logs onlyoffice"
  [L_oo_app]="Nextcloud-App ONLYOFFICE"
  [L_oo_conn]="ONLYOFFICE mit Nextcloud verbunden"
  [W_oo_proxy]="ONLYOFFICE noch nicht verbunden - Proxy für %s einrichten, dann: occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE noch nicht verbunden - einige Minuten warten, dann: occ onlyoffice:documentserver --check"
  [W_oo_app]="ONLYOFFICE-App konnte nicht aus dem App Store installiert werden - später unter Apps installieren"
  [L_dbmaint]="Datenbankwartung"
  [L_upgrades]="Automatische Sicherheitsupdates"
  [E_sha]="SHA256-Prüfsumme stimmt nicht für %s"
  [L_oo_wait]="Warte auf den Start von OnlyOffice (der erste Start dauert einige Minuten)"
  [L_oo_check]="Prüfe die Verbindung Nextcloud - OnlyOffice"
  [L_finish]="Zugangsdaten speichern und aufräumen"
  [L_logclear]="Installation der App Clear Log (Schaltfläche zum Leeren des Logs)"
  [E_step]="Schritt fehlgeschlagen. Letzte Zeilen von %s:"
  [f_log]="Installationsprotokoll:"
  [t_nc_lang]="Nextcloud-Sprache"
  [q_nc_lang]="Standardsprache der Nextcloud-Oberfläche\n(jeder Benutzer kann sie in den persönlichen Einstellungen ändern):"
  [nc_lang_other]="Andere (Sprachcode eingeben)"
  [q_nc_lang_code]="Nextcloud-Sprachcode (z. B. it, nl, pt_BR, zh_CN):"
  [sum_lang]="Nextcloud-Sprache: %s"
  [e_lang]="Ungültiger Sprachcode: %s"
  [f_donate]="Gefällt es dir? Spendier mir einen Kaffee:"
  [b_back]="Zurück"
  [b_create]="Erstellen"
  [q_php_mem]="PHP-Speicherlimit pro Anfrage (memory_limit, z. B. 512M, 1G, 2G):"
  [sum_php_mem]="PHP memory_limit: %s"
  [e_php_mem]="Ungültiger PHP-Speicherwert: %s (z. B. 512M oder 2G)"
)

# shellcheck disable=SC2034
declare -A I18N_pl=(
  [lang_title]="Język"
  [lang_text]="Wybierz język instalatora:"
  [b_yes]="Tak"
  [b_no]="Nie"
  [b_ok]="OK"
  [b_cancel]="Anuluj"
  [h_sub]="Instalator LXC dla Proxmox VE"
  [cancelled]="Anulowano - nic nie zostało utworzone"
  [failed_line]="Błąd w linii %s: %s"
  [mode_title]="Typ instalacji"
  [mode_text]="Wybierz typ instalacji:"
  [mode_default]="Domyślne ustawienia  (CTID %s, %s CPU, %s MiB, %s, DHCP)"
  [mode_custom]="Własne ustawienia   (kontener, magazyny, sieć, wersje...)"
  [t_container]="Kontener"
  [t_data]="Wolumen danych"
  [t_network]="Sieć"
  [t_video]="Miniatury wideo"
  [t_summary]="Podsumowanie"
  [t_imaginary_menu]="Imaginary (szybkie podglądy)"
  [t_sys_storage]="Magazyn dysku systemowego"
  [t_data_storage]="Magazyn wolumenu danych"
  [select_storage]="Wybierz magazyn:"
  [storage_free]="%-8s wolne %s GiB"
  [q_ctid]="ID kontenera:"
  [q_hostname]="Nazwa hosta:"
  [q_cores]="Rdzenie CPU:"
  [q_ram]="RAM (MiB):"
  [q_swap]="Swap (MiB):"
  [q_disk]="Rozmiar dysku systemowego (GiB):"
  [q_data_size]="Rozmiar wolumenu danych (GiB):"
  [q_data_path]="Ścieżka danych wewnątrz kontenera:"
  [q_tags]="Tagi Proxmox, oddzielone ';':"
  [q_bridge]="Mostek sieciowy:"
  [q_ip]="IPv4: 'dhcp' lub CIDR (np. 192.168.1.50/24):"
  [q_gw]="Brama:"
  [q_dns]="Serwer DNS (puste = jak na hoście):"
  [q_version]="Wersja Nextcloud ('latest' lub np. 35.0.3):"
  [q_admin_pass]="Hasło administratora (puste = wygeneruj):"
  [q_phone]="Domyślny region telefonów (GB, DE, PL...), puste = pomiń:"
  [q_upload]="Limit wysyłania PHP na żądanie (np. 16G):"
  [q_ffmpeg]="Zainstalować ffmpeg dla miniatur wideo?"
  [q_domain]="Domena publiczna (np. cloud.example.com), puste = tylko LAN:"
  [q_proxy]="IP reverse proxy, puste = brak:"
  [q_admin_user]="Nazwa administratora:"
  [im_text]="Jak generować podglądy?"
  [im_local]="Zainstaluj Imaginary tutaj (Docker w tym LXC, 127.0.0.1)"
  [im_external]="Użyj istniejącego Imaginary (podaj adres URL)"
  [im_none]="Bez Imaginary (wbudowane podglądy PHP)"
  [q_im_url]="Adres istniejącego Imaginary (np. http://192.168.1.10:9000):"
  [q_oo]="Zainstalować OnlyOffice Document Server?\n\nDziała w Dockerze w tym LXC i jest łączony z Nextcloud.\nPotrzebuje ok. 2-3 GB RAM i ~5 GB dysku."
  [q_oo_domain]="Domena publiczna dla OnlyOffice (np. office.example.com).\nPuste = http://<IP-LXC>:%s (tylko LAN):"
  [q_oo_image]="Obraz Dockera:"
  [q_oo_port]="Port OnlyOffice w LXC (cel reverse proxy):"
  [none]="brak"
  [sum_ct]="CTID %s (%s), %s CPU, %s MiB RAM"
  [sum_disks]="System: %s %s GiB   Dane: %s %s GiB -> %s"
  [sum_net]="Sieć: %s, %s"
  [sum_nc]="Nextcloud %s, domena: %s, proxy: %s"
  [sum_admin]="Administrator: %s"
  [sum_im]="Imaginary: %s, ffmpeg: %s"
  [sum_oo]="OnlyOffice: %s"
  [sum_auto]="(RAM/dysk zostaną zwiększone automatycznie, jeśli OnlyOffice potrzebuje więcej)"
  [sum_q]="Utworzyć kontener teraz?"
  [e_no_storage]="Brak aktywnego magazynu z zawartością '%s'"
  [e_root]="Uruchom jako root na hoście Proxmox"
  [e_notpve]="To nie jest host Proxmox VE"
  [e_nopct]="Nie znaleziono 'pct'"
  [e_ctid]="Nieprawidłowy CTID: %s"
  [e_num]="%s musi być liczbą (otrzymano '%s')"
  [e_inuse]="ID %s jest już zajęte"
  [e_cidr]="IP musi być w formacie CIDR, np. 192.168.1.50/24"
  [e_gw]="Statyczny IP wymaga bramy"
  [e_version]="Nieprawidłowa wersja: %s"
  [e_im_url]="Adres Imaginary musi wyglądać jak http://192.168.1.10:9000 (otrzymano '%s')"
  [e_im_mode]="IMAGINARY_MODE musi być local, external lub none"
  [e_oo_domain]="Nieprawidłowa domena OnlyOffice: %s"
  [e_oo_port]="Nieprawidłowy port OnlyOffice: %s (nie 80 ani 9000)"
  [w_oo_ram]="OnlyOffice potrzebuje więcej pamięci: RAM zwiększono z %s do %s MiB"
  [w_oo_disk]="Obraz OnlyOffice jest duży: dysk systemowy zwiększono z %s do %s GiB"
  [i_tpl_update]="Aktualizacja listy szablonów"
  [e_tpl_storage]="Brak magazynu dla szablonów (vztmpl)"
  [e_tpl_notfound]="Nie znaleziono szablonu Ubuntu 26.04 (pveam available)"
  [i_tpl_download]="Pobieranie %s"
  [ok_tpl]="Szablon: %s"
  [i_create]="Tworzenie LXC %s"
  [ok_created]="LXC %s utworzony"
  [i_start]="Uruchamianie LXC %s"
  [ok_net]="Sieć działa"
  [e_net]="Brak sieci w kontenerze po 60 s"
  [i_install]="Instalacja wewnątrz kontenera (5-15 min)"
  [e_install]="Instalacja w LXC %s nie powiodła się (zobacz komunikaty powyżej)"
  [hint_destroy]="Usunięcie niedokończonego kontenera:"
  [ok_installed]="Nextcloud zainstalowany"
  [ok_notes]="Notatki Proxmox ustawione"
  [ok_occ]="Nextcloud odpowiada (occ status)"
  [w_occ]="occ status nie potwierdził działającej instancji"
  [ok_web]="Serwer WWW odpowiada na /status.php"
  [w_web]="Serwer WWW nie odpowiedział na /status.php"
  [ok_im]="Imaginary odpowiada pod %s (%s)"
  [w_im_local]="Imaginary nie odpowiada (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="Zewnętrzny Imaginary %s nie odpowiada z tego LXC"
  [ok_oo]="OnlyOffice działa na porcie %s"
  [ok_oo_conn]="Nextcloud jest połączony z OnlyOffice"
  [w_oo_conn]="Nextcloud nie jest jeszcze połączony z OnlyOffice (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice nie jest jeszcze gotowy (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="Nextcloud jest gotowy!"
  [f_lan]="Adres (LAN):"
  [f_public]="Adres (publiczny):"
  [f_proxy_hint]="(skieruj reverse proxy na http://%s:80)"
  [f_oo_hint]="(skieruj reverse proxy na http://%s:%s, włącz WebSockets)"
  [f_admin_user]="Administrator:"
  [f_admin_pass]="Hasło:"
  [f_creds]="Dane logowania zapisano w kontenerze:"
  [L_locale]="Język systemu (locale)"
  [L_upgrade]="Aktualizacja systemu"
  [L_pkgs]="Pakiety: Apache, PHP, PostgreSQL, Redis"
  [L_php]="Ustawienia PHP %s"
  [L_db]="Baza danych PostgreSQL"
  [L_dl]="Pobieranie Nextcloud %s"
  [L_apache]="Serwer WWW Apache"
  [L_ncinst]="Instalacja Nextcloud"
  [L_cfg]="Konfiguracja"
  [L_cron]="Zadania w tle (cron)"
  [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Podglądy przez Imaginary: %s (%s)"
  [W_im_local]="Imaginary jeszcze nie odpowiada na /health - sprawdź: docker logs imaginary"
  [W_im_ext]="%s nie odpowiada na /health - sprawdź, czy działa i dopuszcza ten LXC (port/zapora)"
  [L_oo]="OnlyOffice Document Server (%s, port %s) - pierwsze uruchomienie trwa kilka minut"
  [W_oo_health]="OnlyOffice nie jest jeszcze gotowy - sprawdź: docker logs onlyoffice"
  [L_oo_app]="Aplikacja ONLYOFFICE w Nextcloud"
  [L_oo_conn]="ONLYOFFICE połączony z Nextcloud"
  [W_oo_proxy]="ONLYOFFICE jeszcze niepołączony - skonfiguruj proxy dla %s, potem: occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE jeszcze niepołączony - poczekaj kilka minut, potem: occ onlyoffice:documentserver --check"
  [W_oo_app]="Nie udało się zainstalować aplikacji ONLYOFFICE ze sklepu - zainstaluj ją później w Aplikacjach"
  [L_dbmaint]="Konserwacja bazy danych"
  [L_upgrades]="Automatyczne aktualizacje bezpieczeństwa"
  [E_sha]="Niezgodna suma SHA256 dla %s"
  [L_oo_wait]="Oczekiwanie na start OnlyOffice (pierwsze uruchomienie trwa kilka minut)"
  [L_oo_check]="Sprawdzanie połączenia Nextcloud - OnlyOffice"
  [L_finish]="Zapisywanie danych logowania i sprzątanie"
  [L_logclear]="Instalacja aplikacji Clear Log (przycisk czyszczenia dziennika)"
  [E_step]="Krok nie powiódł się. Ostatnie linie %s:"
  [f_log]="Dziennik instalacji:"
  [t_nc_lang]="Język Nextcloud"
  [q_nc_lang]="Domyślny język interfejsu Nextcloud\n(każdy użytkownik może go zmienić w ustawieniach osobistych):"
  [nc_lang_other]="Inny (podaj kod języka)"
  [q_nc_lang_code]="Kod języka Nextcloud (np. it, nl, pt_BR, zh_CN):"
  [sum_lang]="Język Nextcloud: %s"
  [e_lang]="Nieprawidłowy kod języka: %s"
  [f_donate]="Podoba się? Postaw mi kawę:"
  [b_back]="Wstecz"
  [b_create]="Utwórz"
  [q_php_mem]="Limit pamięci PHP na żądanie (memory_limit, np. 512M, 1G, 2G):"
  [sum_php_mem]="PHP memory_limit: %s"
  [e_php_mem]="Nieprawidłowa wartość pamięci PHP: %s (np. 512M lub 2G)"
)

# shellcheck disable=SC2034
declare -A I18N_fr=(
  [lang_title]="Langue"
  [lang_text]="Choisissez la langue de l'installateur :"
  [b_yes]="Oui"
  [b_no]="Non"
  [b_ok]="OK"
  [b_cancel]="Annuler"
  [h_sub]="Installateur LXC pour Proxmox VE"
  [cancelled]="Annulé - rien n'a été créé"
  [failed_line]="Erreur à la ligne %s : %s"
  [mode_title]="Type d'installation"
  [mode_text]="Choisissez le type d'installation :"
  [mode_default]="Paramètres par défaut  (CTID %s, %s CPU, %s Mio, %s, DHCP)"
  [mode_custom]="Paramètres personnalisés (conteneur, stockage, réseau, versions...)"
  [t_container]="Conteneur"
  [t_data]="Volume de données"
  [t_network]="Réseau"
  [t_video]="Miniatures vidéo"
  [t_summary]="Récapitulatif"
  [t_imaginary_menu]="Imaginary (aperçus rapides)"
  [t_sys_storage]="Stockage du disque système"
  [t_data_storage]="Stockage du volume de données"
  [select_storage]="Choisissez le stockage :"
  [storage_free]="%-8s libre %s Gio"
  [q_ctid]="ID du conteneur :"
  [q_hostname]="Nom d'hôte :"
  [q_cores]="Cœurs CPU :"
  [q_ram]="RAM (Mio) :"
  [q_swap]="Swap (Mio) :"
  [q_disk]="Taille du disque système (Gio) :"
  [q_data_size]="Taille du volume de données (Gio) :"
  [q_data_path]="Chemin des données dans le conteneur :"
  [q_tags]="Tags Proxmox, séparés par ';' :"
  [q_bridge]="Pont réseau :"
  [q_ip]="IPv4 : 'dhcp' ou CIDR (ex. 192.168.1.50/24) :"
  [q_gw]="Passerelle :"
  [q_dns]="Serveur DNS (vide = comme l'hôte) :"
  [q_version]="Version de Nextcloud ('latest' ou ex. 35.0.3) :"
  [q_admin_pass]="Mot de passe admin (vide = générer) :"
  [q_phone]="Région téléphonique par défaut (GB, DE, FR...), vide = ignorer :"
  [q_upload]="Limite d'envoi PHP par requête (ex. 16G) :"
  [q_ffmpeg]="Installer ffmpeg pour les miniatures vidéo ?"
  [q_domain]="Domaine public (ex. cloud.example.com), vide = LAN uniquement :"
  [q_proxy]="IP du reverse proxy, vide = aucun :"
  [q_admin_user]="Nom de l'administrateur :"
  [im_text]="Comment générer les aperçus ?"
  [im_local]="Installer Imaginary ici (Docker dans ce LXC, 127.0.0.1)"
  [im_external]="Utiliser un Imaginary existant (saisir son URL)"
  [im_none]="Sans Imaginary (aperçus PHP intégrés)"
  [q_im_url]="URL de l'Imaginary existant (ex. http://192.168.1.10:9000) :"
  [q_oo]="Installer OnlyOffice Document Server ?\n\nTourne dans Docker dans ce LXC et est connecté à Nextcloud.\nNécessite environ 2-3 Go de RAM et ~5 Go de disque."
  [q_oo_domain]="Domaine public pour OnlyOffice (ex. office.example.com).\nVide = http://<IP-LXC>:%s (LAN uniquement) :"
  [q_oo_image]="Image Docker :"
  [q_oo_port]="Port d'OnlyOffice sur le LXC (cible du reverse proxy) :"
  [none]="aucun"
  [sum_ct]="CTID %s (%s), %s CPU, %s Mio de RAM"
  [sum_disks]="Système : %s %s Gio   Données : %s %s Gio -> %s"
  [sum_net]="Réseau : %s, %s"
  [sum_nc]="Nextcloud %s, domaine : %s, proxy : %s"
  [sum_admin]="Admin : %s"
  [sum_im]="Imaginary : %s, ffmpeg : %s"
  [sum_oo]="OnlyOffice : %s"
  [sum_auto]="(RAM/disque augmentés automatiquement si OnlyOffice en a besoin)"
  [sum_q]="Créer le conteneur maintenant ?"
  [e_no_storage]="Aucun stockage actif avec le contenu '%s'"
  [e_root]="Exécutez en root sur l'hôte Proxmox"
  [e_notpve]="Ce n'est pas un hôte Proxmox VE"
  [e_nopct]="'pct' introuvable"
  [e_ctid]="CTID invalide : %s"
  [e_num]="%s doit être un nombre (reçu '%s')"
  [e_inuse]="L'ID %s est déjà utilisé"
  [e_cidr]="L'IP doit être au format CIDR, ex. 192.168.1.50/24"
  [e_gw]="Une passerelle est requise pour une IP statique"
  [e_version]="Version invalide : %s"
  [e_im_url]="L'URL d'Imaginary doit ressembler à http://192.168.1.10:9000 (reçu '%s')"
  [e_im_mode]="IMAGINARY_MODE doit être local, external ou none"
  [e_oo_domain]="Domaine OnlyOffice invalide : %s"
  [e_oo_port]="Port OnlyOffice invalide : %s (ni 80 ni 9000)"
  [w_oo_ram]="OnlyOffice a besoin de plus de mémoire : RAM augmentée de %s à %s Mio"
  [w_oo_disk]="L'image OnlyOffice est volumineuse : disque système augmenté de %s à %s Gio"
  [i_tpl_update]="Mise à jour de la liste des modèles"
  [e_tpl_storage]="Aucun stockage pour les modèles (vztmpl)"
  [e_tpl_notfound]="Modèle Ubuntu 26.04 introuvable (pveam available)"
  [i_tpl_download]="Téléchargement de %s"
  [ok_tpl]="Modèle : %s"
  [i_create]="Création du LXC %s"
  [ok_created]="LXC %s créé"
  [i_start]="Démarrage du LXC %s"
  [ok_net]="Le réseau fonctionne"
  [e_net]="Pas de réseau dans le conteneur après 60 s"
  [i_install]="Installation dans le conteneur (5-15 min)"
  [e_install]="L'installation dans le LXC %s a échoué (voir la sortie ci-dessus)"
  [hint_destroy]="Pour supprimer le conteneur inachevé :"
  [ok_installed]="Nextcloud installé"
  [ok_notes]="Notes Proxmox définies"
  [ok_occ]="Nextcloud répond (occ status)"
  [w_occ]="occ status n'a pas confirmé une instance active"
  [ok_web]="Le serveur web répond à /status.php"
  [w_web]="Le serveur web n'a pas répondu à /status.php"
  [ok_im]="Imaginary répond à %s (%s)"
  [w_im_local]="Imaginary ne répond pas (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="L'Imaginary externe %s ne répond pas depuis ce LXC"
  [ok_oo]="OnlyOffice fonctionne sur le port %s"
  [ok_oo_conn]="Nextcloud est connecté à OnlyOffice"
  [w_oo_conn]="Nextcloud n'est pas encore connecté à OnlyOffice (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice n'est pas encore prêt (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="Nextcloud est prêt !"
  [f_lan]="Adresse (LAN) :"
  [f_public]="Adresse (publique) :"
  [f_proxy_hint]="(faites pointer le reverse proxy vers http://%s:80)"
  [f_oo_hint]="(faites pointer le reverse proxy vers http://%s:%s, activez WebSockets)"
  [f_admin_user]="Admin :"
  [f_admin_pass]="Mot de passe :"
  [f_creds]="Les identifiants sont enregistrés dans le conteneur :"
  [L_locale]="Langue du système (locale)"
  [L_upgrade]="Mise à jour du système"
  [L_pkgs]="Paquets : Apache, PHP, PostgreSQL, Redis"
  [L_php]="Paramètres PHP %s"
  [L_db]="Base de données PostgreSQL"
  [L_dl]="Téléchargement de Nextcloud %s"
  [L_apache]="Serveur web Apache"
  [L_ncinst]="Installation de Nextcloud"
  [L_cfg]="Configuration"
  [L_cron]="Tâches de fond (cron)"
  [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Aperçus via Imaginary : %s (%s)"
  [W_im_local]="Imaginary ne répond pas encore à /health - vérifiez : docker logs imaginary"
  [W_im_ext]="%s ne répond pas à /health - vérifiez qu'il tourne et autorise ce LXC (port/pare-feu)"
  [L_oo]="OnlyOffice Document Server (%s, port %s) - le premier démarrage prend quelques minutes"
  [W_oo_health]="OnlyOffice n'est pas encore prêt - vérifiez : docker logs onlyoffice"
  [L_oo_app]="Application ONLYOFFICE pour Nextcloud"
  [L_oo_conn]="ONLYOFFICE connecté à Nextcloud"
  [W_oo_proxy]="ONLYOFFICE pas encore connecté - configurez le proxy pour %s, puis : occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE pas encore connecté - attendez quelques minutes, puis : occ onlyoffice:documentserver --check"
  [W_oo_app]="Impossible d'installer l'application ONLYOFFICE depuis le magasin - installez-la plus tard dans Applications"
  [L_dbmaint]="Maintenance de la base de données"
  [L_upgrades]="Mises à jour de sécurité automatiques"
  [E_sha]="Somme SHA256 incorrecte pour %s"
  [L_oo_wait]="Attente du démarrage d'OnlyOffice (le premier démarrage prend quelques minutes)"
  [L_oo_check]="Vérification de la connexion Nextcloud - OnlyOffice"
  [L_finish]="Enregistrement des identifiants et nettoyage"
  [L_logclear]="Installation de l'application Clear Log (bouton de vidage du journal)"
  [E_step]="L'étape a échoué. Dernières lignes de %s :"
  [f_log]="Journal d'installation :"
  [t_nc_lang]="Langue de Nextcloud"
  [q_nc_lang]="Langue par défaut de l'interface Nextcloud\n(chaque utilisateur peut la changer dans ses paramètres personnels) :"
  [nc_lang_other]="Autre (saisir un code de langue)"
  [q_nc_lang_code]="Code de langue Nextcloud (ex. it, nl, pt_BR, zh_CN) :"
  [sum_lang]="Langue de Nextcloud : %s"
  [e_lang]="Code de langue invalide : %s"
  [f_donate]="Ça vous plaît ? Offrez-moi un café :"
  [b_back]="Retour"
  [b_create]="Créer"
  [q_php_mem]="Limite mémoire PHP par requête (memory_limit, ex. 512M, 1G, 2G) :"
  [sum_php_mem]="PHP memory_limit : %s"
  [e_php_mem]="Valeur mémoire PHP invalide : %s (ex. 512M ou 2G)"
)

# shellcheck disable=SC2034
declare -A I18N_es=(
  [lang_title]="Idioma"
  [lang_text]="Elige el idioma del instalador:"
  [b_yes]="Sí"
  [b_no]="No"
  [b_ok]="Aceptar"
  [b_cancel]="Cancelar"
  [h_sub]="Instalador LXC para Proxmox VE"
  [cancelled]="Cancelado - no se creó nada"
  [failed_line]="Error en la línea %s: %s"
  [mode_title]="Tipo de instalación"
  [mode_text]="Elige el tipo de instalación:"
  [mode_default]="Configuración predeterminada  (CTID %s, %s CPU, %s MiB, %s, DHCP)"
  [mode_custom]="Configuración personalizada (contenedor, almacenamiento, red, versiones...)"
  [t_container]="Contenedor"
  [t_data]="Volumen de datos"
  [t_network]="Red"
  [t_video]="Miniaturas de vídeo"
  [t_summary]="Resumen"
  [t_imaginary_menu]="Imaginary (vistas previas rápidas)"
  [t_sys_storage]="Almacenamiento del disco del sistema"
  [t_data_storage]="Almacenamiento del volumen de datos"
  [select_storage]="Elige el almacenamiento:"
  [storage_free]="%-8s libre %s GiB"
  [q_ctid]="ID del contenedor:"
  [q_hostname]="Nombre de host:"
  [q_cores]="Núcleos de CPU:"
  [q_ram]="RAM (MiB):"
  [q_swap]="Swap (MiB):"
  [q_disk]="Tamaño del disco del sistema (GiB):"
  [q_data_size]="Tamaño del volumen de datos (GiB):"
  [q_data_path]="Ruta de los datos dentro del contenedor:"
  [q_tags]="Etiquetas de Proxmox, separadas por ';':"
  [q_bridge]="Puente de red:"
  [q_ip]="IPv4: 'dhcp' o CIDR (p. ej. 192.168.1.50/24):"
  [q_gw]="Puerta de enlace:"
  [q_dns]="Servidor DNS (vacío = igual que el host):"
  [q_version]="Versión de Nextcloud ('latest' o p. ej. 35.0.3):"
  [q_admin_pass]="Contraseña del administrador (vacío = generar):"
  [q_phone]="Región telefónica predeterminada (GB, DE, ES...), vacío = omitir:"
  [q_upload]="Límite de subida de PHP por solicitud (p. ej. 16G):"
  [q_ffmpeg]="¿Instalar ffmpeg para miniaturas de vídeo?"
  [q_domain]="Dominio público (p. ej. cloud.example.com), vacío = solo LAN:"
  [q_proxy]="IP del proxy inverso, vacío = ninguno:"
  [q_admin_user]="Nombre del administrador:"
  [im_text]="¿Cómo generar las vistas previas?"
  [im_local]="Instalar Imaginary aquí (Docker en este LXC, 127.0.0.1)"
  [im_external]="Usar un Imaginary existente (indicar su URL)"
  [im_none]="Sin Imaginary (vistas previas PHP integradas)"
  [q_im_url]="URL del Imaginary existente (p. ej. http://192.168.1.10:9000):"
  [q_oo]="¿Instalar OnlyOffice Document Server?\n\nSe ejecuta en Docker dentro de este LXC y se conecta a Nextcloud.\nNecesita unos 2-3 GB de RAM y ~5 GB de disco."
  [q_oo_domain]="Dominio público para OnlyOffice (p. ej. office.example.com).\nVacío = http://<IP-LXC>:%s (solo LAN):"
  [q_oo_image]="Imagen de Docker:"
  [q_oo_port]="Puerto de OnlyOffice en el LXC (destino del proxy inverso):"
  [none]="ninguno"
  [sum_ct]="CTID %s (%s), %s CPU, %s MiB de RAM"
  [sum_disks]="Sistema: %s %s GiB   Datos: %s %s GiB -> %s"
  [sum_net]="Red: %s, %s"
  [sum_nc]="Nextcloud %s, dominio: %s, proxy: %s"
  [sum_admin]="Administrador: %s"
  [sum_im]="Imaginary: %s, ffmpeg: %s"
  [sum_oo]="OnlyOffice: %s"
  [sum_auto]="(la RAM y el disco se aumentan automáticamente si OnlyOffice necesita más)"
  [sum_q]="¿Crear el contenedor ahora?"
  [e_no_storage]="No hay almacenamiento activo con contenido '%s'"
  [e_root]="Ejecuta como root en el host Proxmox"
  [e_notpve]="Este no es un host Proxmox VE"
  [e_nopct]="No se encontró 'pct'"
  [e_ctid]="CTID no válido: %s"
  [e_num]="%s debe ser un número (se recibió '%s')"
  [e_inuse]="El ID %s ya está en uso"
  [e_cidr]="La IP debe estar en formato CIDR, p. ej. 192.168.1.50/24"
  [e_gw]="Una IP estática necesita una puerta de enlace"
  [e_version]="Versión no válida: %s"
  [e_im_url]="La URL de Imaginary debe ser como http://192.168.1.10:9000 (se recibió '%s')"
  [e_im_mode]="IMAGINARY_MODE debe ser local, external o none"
  [e_oo_domain]="Dominio de OnlyOffice no válido: %s"
  [e_oo_port]="Puerto de OnlyOffice no válido: %s (ni 80 ni 9000)"
  [w_oo_ram]="OnlyOffice necesita más memoria: RAM aumentada de %s a %s MiB"
  [w_oo_disk]="La imagen de OnlyOffice es grande: disco del sistema aumentado de %s a %s GiB"
  [i_tpl_update]="Actualizando la lista de plantillas"
  [e_tpl_storage]="No hay almacenamiento para plantillas (vztmpl)"
  [e_tpl_notfound]="No se encontró la plantilla de Ubuntu 26.04 (pveam available)"
  [i_tpl_download]="Descargando %s"
  [ok_tpl]="Plantilla: %s"
  [i_create]="Creando el LXC %s"
  [ok_created]="LXC %s creado"
  [i_start]="Iniciando el LXC %s"
  [ok_net]="La red funciona"
  [e_net]="Sin red en el contenedor tras 60 s"
  [i_install]="Instalando dentro del contenedor (5-15 min)"
  [e_install]="La instalación en el LXC %s falló (ver la salida de arriba)"
  [hint_destroy]="Para eliminar el contenedor incompleto:"
  [ok_installed]="Nextcloud instalado"
  [ok_notes]="Notas de Proxmox establecidas"
  [ok_occ]="Nextcloud responde (occ status)"
  [w_occ]="occ status no confirmó una instancia en funcionamiento"
  [ok_web]="El servidor web responde a /status.php"
  [w_web]="El servidor web no respondió a /status.php"
  [ok_im]="Imaginary responde en %s (%s)"
  [w_im_local]="Imaginary no responde (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="El Imaginary externo %s no responde desde este LXC"
  [ok_oo]="OnlyOffice funciona en el puerto %s"
  [ok_oo_conn]="Nextcloud está conectado a OnlyOffice"
  [w_oo_conn]="Nextcloud aún no está conectado a OnlyOffice (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice aún no está listo (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="¡Nextcloud está listo!"
  [f_lan]="Dirección (LAN):"
  [f_public]="Dirección (pública):"
  [f_proxy_hint]="(apunta el proxy inverso a http://%s:80)"
  [f_oo_hint]="(apunta el proxy inverso a http://%s:%s, activa WebSockets)"
  [f_admin_user]="Administrador:"
  [f_admin_pass]="Contraseña:"
  [f_creds]="Las credenciales se guardaron en el contenedor:"
  [L_locale]="Idioma del sistema (locale)"
  [L_upgrade]="Actualización del sistema"
  [L_pkgs]="Paquetes: Apache, PHP, PostgreSQL, Redis"
  [L_php]="Ajustes de PHP %s"
  [L_db]="Base de datos PostgreSQL"
  [L_dl]="Descargando Nextcloud %s"
  [L_apache]="Servidor web Apache"
  [L_ncinst]="Instalando Nextcloud"
  [L_cfg]="Configuración"
  [L_cron]="Tareas en segundo plano (cron)"
  [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Vistas previas con Imaginary: %s (%s)"
  [W_im_local]="Imaginary aún no responde a /health - revisa: docker logs imaginary"
  [W_im_ext]="%s no responde a /health - comprueba que funciona y permite este LXC (puerto/cortafuegos)"
  [L_oo]="OnlyOffice Document Server (%s, puerto %s) - el primer arranque tarda unos minutos"
  [W_oo_health]="OnlyOffice aún no está listo - revisa: docker logs onlyoffice"
  [L_oo_app]="Aplicación ONLYOFFICE para Nextcloud"
  [L_oo_conn]="ONLYOFFICE conectado a Nextcloud"
  [W_oo_proxy]="ONLYOFFICE aún no conectado - configura el proxy para %s y luego: occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE aún no conectado - espera unos minutos y luego: occ onlyoffice:documentserver --check"
  [W_oo_app]="No se pudo instalar la aplicación ONLYOFFICE desde la tienda - instálala más tarde en Aplicaciones"
  [L_dbmaint]="Mantenimiento de la base de datos"
  [L_upgrades]="Actualizaciones de seguridad automáticas"
  [E_sha]="La suma SHA256 no coincide para %s"
  [L_oo_wait]="Esperando a que arranque OnlyOffice (el primer arranque tarda unos minutos)"
  [L_oo_check]="Comprobando la conexión Nextcloud - OnlyOffice"
  [L_finish]="Guardando credenciales y limpiando"
  [L_logclear]="Instalando la app Clear Log (botón para vaciar el registro)"
  [E_step]="El paso falló. Últimas líneas de %s:"
  [f_log]="Registro de instalación:"
  [t_nc_lang]="Idioma de Nextcloud"
  [q_nc_lang]="Idioma predeterminado de la interfaz de Nextcloud\n(cada usuario puede cambiarlo en su configuración personal):"
  [nc_lang_other]="Otro (introducir un código de idioma)"
  [q_nc_lang_code]="Código de idioma de Nextcloud (p. ej. it, nl, pt_BR, zh_CN):"
  [sum_lang]="Idioma de Nextcloud: %s"
  [e_lang]="Código de idioma no válido: %s"
  [f_donate]="¿Te gusta? Invítame a un café:"
  [b_back]="Atrás"
  [b_create]="Crear"
  [q_php_mem]="Límite de memoria de PHP por solicitud (memory_limit, p. ej. 512M, 1G, 2G):"
  [sum_php_mem]="PHP memory_limit: %s"
  [e_php_mem]="Valor de memoria PHP no válido: %s (p. ej. 512M o 2G)"
)

# shellcheck disable=SC2034
declare -A I18N_it=(
  [lang_title]="Lingua"
  [lang_text]="Scegli la lingua dell'installer:"
  [b_yes]="Sì"
  [b_no]="No"
  [b_ok]="OK"
  [b_cancel]="Annulla"
  [h_sub]="Installer LXC per Proxmox VE"
  [cancelled]="Annullato - non è stato creato nulla"
  [failed_line]="Errore alla riga %s: %s"
  [mode_title]="Tipo di installazione"
  [mode_text]="Scegli il tipo di installazione:"
  [mode_default]="Impostazioni predefinite  (CTID %s, %s CPU, %s MiB, %s, DHCP)"
  [mode_custom]="Impostazioni personalizzate (container, storage, rete, versioni...)"
  [t_container]="Container"
  [t_data]="Volume dati"
  [t_network]="Rete"
  [t_video]="Miniature video"
  [t_summary]="Riepilogo"
  [t_imaginary_menu]="Imaginary (anteprime veloci)"
  [t_sys_storage]="Storage del disco di sistema"
  [t_data_storage]="Storage del volume dati"
  [select_storage]="Scegli lo storage:"
  [storage_free]="%-8s liberi %s GiB"
  [q_ctid]="ID del container:"
  [q_hostname]="Nome host:"
  [q_cores]="Core CPU:"
  [q_ram]="RAM (MiB):"
  [q_swap]="Swap (MiB):"
  [q_disk]="Dimensione del disco di sistema (GiB):"
  [q_data_size]="Dimensione del volume dati (GiB):"
  [q_data_path]="Percorso dei dati nel container:"
  [q_tags]="Tag Proxmox, separati da ';':"
  [q_bridge]="Bridge di rete:"
  [q_ip]="IPv4: 'dhcp' o CIDR (es. 192.168.1.50/24):"
  [q_gw]="Gateway:"
  [q_dns]="Server DNS (vuoto = come l'host):"
  [q_version]="Versione di Nextcloud ('latest' o es. 35.0.3):"
  [q_admin_pass]="Password dell'amministratore (vuoto = genera):"
  [q_phone]="Regione telefonica predefinita (GB, DE, IT...), vuoto = salta:"
  [q_upload]="Limite di upload PHP per richiesta (es. 16G):"
  [q_ffmpeg]="Installare ffmpeg per le miniature video?"
  [q_domain]="Dominio pubblico (es. cloud.example.com), vuoto = solo LAN:"
  [q_proxy]="IP del reverse proxy, vuoto = nessuno:"
  [q_admin_user]="Nome dell'amministratore:"
  [im_text]="Come generare le anteprime?"
  [im_local]="Installa Imaginary qui (Docker in questo LXC, 127.0.0.1)"
  [im_external]="Usa un Imaginary esistente (inserisci l'URL)"
  [im_none]="Senza Imaginary (anteprime PHP integrate)"
  [q_im_url]="URL dell'Imaginary esistente (es. http://192.168.1.10:9000):"
  [q_oo]="Installare OnlyOffice Document Server?\n\nGira in Docker in questo LXC ed è collegato a Nextcloud.\nRichiede circa 2-3 GB di RAM e ~5 GB di disco."
  [q_oo_domain]="Dominio pubblico per OnlyOffice (es. office.example.com).\nVuoto = http://<IP-LXC>:%s (solo LAN):"
  [q_oo_image]="Immagine Docker:"
  [q_oo_port]="Porta di OnlyOffice nel LXC (destinazione del reverse proxy):"
  [none]="nessuno"
  [sum_ct]="CTID %s (%s), %s CPU, %s MiB di RAM"
  [sum_disks]="Sistema: %s %s GiB   Dati: %s %s GiB -> %s"
  [sum_net]="Rete: %s, %s"
  [sum_nc]="Nextcloud %s, dominio: %s, proxy: %s"
  [sum_admin]="Amministratore: %s"
  [sum_im]="Imaginary: %s, ffmpeg: %s"
  [sum_oo]="OnlyOffice: %s"
  [sum_auto]="(RAM e disco vengono aumentati automaticamente se OnlyOffice ne ha bisogno)"
  [sum_q]="Creare il container ora?"
  [e_no_storage]="Nessuno storage attivo con contenuto '%s'"
  [e_root]="Esegui come root sull'host Proxmox"
  [e_notpve]="Questo non è un host Proxmox VE"
  [e_nopct]="'pct' non trovato"
  [e_ctid]="CTID non valido: %s"
  [e_num]="%s deve essere un numero (ricevuto '%s')"
  [e_inuse]="L'ID %s è già in uso"
  [e_cidr]="L'IP deve essere in formato CIDR, es. 192.168.1.50/24"
  [e_gw]="Un IP statico richiede un gateway"
  [e_version]="Versione non valida: %s"
  [e_im_url]="L'URL di Imaginary deve essere come http://192.168.1.10:9000 (ricevuto '%s')"
  [e_im_mode]="IMAGINARY_MODE deve essere local, external o none"
  [e_oo_domain]="Dominio OnlyOffice non valido: %s"
  [e_oo_port]="Porta OnlyOffice non valida: %s (non 80 né 9000)"
  [w_oo_ram]="OnlyOffice richiede più memoria: RAM aumentata da %s a %s MiB"
  [w_oo_disk]="L'immagine di OnlyOffice è grande: disco di sistema aumentato da %s a %s GiB"
  [i_tpl_update]="Aggiornamento dell'elenco dei template"
  [e_tpl_storage]="Nessuno storage per i template (vztmpl)"
  [e_tpl_notfound]="Template Ubuntu 26.04 non trovato (pveam available)"
  [i_tpl_download]="Download di %s"
  [ok_tpl]="Template: %s"
  [i_create]="Creazione del LXC %s"
  [ok_created]="LXC %s creato"
  [i_start]="Avvio del LXC %s"
  [ok_net]="La rete funziona"
  [e_net]="Nessuna rete nel container dopo 60 s"
  [i_install]="Installazione nel container (5-15 min)"
  [e_install]="Installazione nel LXC %s non riuscita (vedi l'output sopra)"
  [hint_destroy]="Per rimuovere il container incompleto:"
  [ok_installed]="Nextcloud installato"
  [ok_notes]="Note di Proxmox impostate"
  [ok_occ]="Nextcloud risponde (occ status)"
  [w_occ]="occ status non ha confermato un'istanza attiva"
  [ok_web]="Il server web risponde a /status.php"
  [w_web]="Il server web non ha risposto a /status.php"
  [ok_im]="Imaginary risponde su %s (%s)"
  [w_im_local]="Imaginary non risponde (pct exec %s -- docker logs imaginary)"
  [w_im_ext]="L'Imaginary esterno %s non risponde da questo LXC"
  [ok_oo]="OnlyOffice funziona sulla porta %s"
  [ok_oo_conn]="Nextcloud è collegato a OnlyOffice"
  [w_oo_conn]="Nextcloud non è ancora collegato a OnlyOffice (occ onlyoffice:documentserver --check)"
  [w_oo_health]="OnlyOffice non è ancora pronto (pct exec %s -- docker logs onlyoffice)"
  [f_ready]="Nextcloud è pronto!"
  [f_lan]="Indirizzo (LAN):"
  [f_public]="Indirizzo (pubblico):"
  [f_proxy_hint]="(punta il reverse proxy su http://%s:80)"
  [f_oo_hint]="(punta il reverse proxy su http://%s:%s, abilita i WebSocket)"
  [f_admin_user]="Amministratore:"
  [f_admin_pass]="Password:"
  [f_creds]="Le credenziali sono salvate nel container:"
  [L_locale]="Lingua di sistema (locale)"
  [L_upgrade]="Aggiornamento del sistema"
  [L_pkgs]="Pacchetti: Apache, PHP, PostgreSQL, Redis"
  [L_php]="Impostazioni PHP %s"
  [L_db]="Database PostgreSQL"
  [L_dl]="Download di Nextcloud %s"
  [L_apache]="Server web Apache"
  [L_ncinst]="Installazione di Nextcloud"
  [L_cfg]="Configurazione"
  [L_cron]="Processi in background (cron)"
  [L_docker]="Docker"
  [L_im_local]="Imaginary (Docker, 127.0.0.1:9000)"
  [L_im]="Anteprime tramite Imaginary: %s (%s)"
  [W_im_local]="Imaginary non risponde ancora a /health - controlla: docker logs imaginary"
  [W_im_ext]="%s non risponde a /health - verifica che sia attivo e consenta questo LXC (porta/firewall)"
  [L_oo]="OnlyOffice Document Server (%s, porta %s) - il primo avvio richiede qualche minuto"
  [W_oo_health]="OnlyOffice non è ancora pronto - controlla: docker logs onlyoffice"
  [L_oo_app]="App ONLYOFFICE per Nextcloud"
  [L_oo_conn]="ONLYOFFICE collegato a Nextcloud"
  [W_oo_proxy]="ONLYOFFICE non ancora collegato - configura il proxy per %s, poi: occ onlyoffice:documentserver --check"
  [W_oo_wait]="ONLYOFFICE non ancora collegato - attendi qualche minuto, poi: occ onlyoffice:documentserver --check"
  [W_oo_app]="Impossibile installare l'app ONLYOFFICE dallo store - installala più tardi in App"
  [L_dbmaint]="Manutenzione del database"
  [L_upgrades]="Aggiornamenti di sicurezza automatici"
  [E_sha]="Checksum SHA256 errato per %s"
  [L_oo_wait]="In attesa dell'avvio di OnlyOffice (il primo avvio richiede qualche minuto)"
  [L_oo_check]="Verifica della connessione Nextcloud - OnlyOffice"
  [L_finish]="Salvataggio delle credenziali e pulizia"
  [L_logclear]="Installazione dell'app Clear Log (pulsante per svuotare il log)"
  [E_step]="Passaggio non riuscito. Ultime righe di %s:"
  [f_log]="Log di installazione:"
  [t_nc_lang]="Lingua di Nextcloud"
  [q_nc_lang]="Lingua predefinita dell'interfaccia di Nextcloud\n(ogni utente può cambiarla nelle impostazioni personali):"
  [nc_lang_other]="Altra (inserisci un codice lingua)"
  [q_nc_lang_code]="Codice lingua di Nextcloud (es. nl, pt_BR, zh_CN):"
  [sum_lang]="Lingua di Nextcloud: %s"
  [e_lang]="Codice lingua non valido: %s"
  [f_donate]="Ti piace? Offrimi un caffè:"
  [b_back]="Indietro"
  [b_create]="Crea"
  [q_php_mem]="Limite di memoria PHP per richiesta (memory_limit, es. 512M, 1G, 2G):"
  [sum_php_mem]="PHP memory_limit: %s"
  [e_php_mem]="Valore di memoria PHP non valido: %s (es. 512M o 2G)"
)

: "${UI_LANG:=}"

t() { # t key [args...] -> translated, formatted text
  local key=$1; shift
  local -n _dict="I18N_${UI_LANG:-en}"
  local fmt=${_dict[$key]:-${I18N_en[$key]:-$key}}
  # shellcheck disable=SC2059
  printf -- "$fmt" "$@"
}

detect_language() {
  case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in
    ru*) echo ru ;; uk*) echo uk ;; de*) echo de ;; pl*) echo pl ;;
    fr*) echo fr ;; es*) echo es ;; it*) echo it ;; *) echo en ;;
  esac
}

choose_language() {
  local def=${UI_LANG:-$DETECTED_LANG}
  UI_LANG=$def
  UI_LANG=$(whiptail --backtitle "$APP LXC" --title "Language / Мова / Язык / Sprache / Język / Langue / Idioma / Lingua" \
    --ok-button "OK" --cancel-button "Cancel" --default-item "$def" \
    --menu "Choose the installer language:" 18 70 8 \
    en "English" \
    uk "Українська" \
    ru "Русский" \
    de "Deutsch" \
    pl "Polski" \
    fr "Français" \
    es "Español" \
    it "Italiano" \
    3>&1 1>&2 2>&3) || cancel
  return 0
}

# whiptail needs a UTF-8 locale for non-latin languages
DETECTED_LANG=$(detect_language)
export LC_ALL=C.UTF-8 LANG=C.UTF-8

header() {
  clear 2>/dev/null || true
  # Nextcloud-blue -> cyan gradient (256 colours)
  local colors=(27 33 39 45 51 87) line n=0
  local banner=(
    '███╗   ██╗███████╗██╗  ██╗████████╗ ██████╗██╗      ██████╗ ██╗   ██╗██████╗ '
    '████╗  ██║██╔════╝╚██╗██╔╝╚══██╔══╝██╔════╝██║     ██╔═══██╗██║   ██║██╔══██╗'
    '██╔██╗ ██║█████╗   ╚███╔╝    ██║   ██║     ██║     ██║   ██║██║   ██║██║  ██║'
    '██║╚██╗██║██╔══╝   ██╔██╗    ██║   ██║     ██║     ██║   ██║██║   ██║██║  ██║'
    '██║ ╚████║███████╗██╔╝ ██╗   ██║   ╚██████╗███████╗╚██████╔╝╚██████╔╝██████╔╝'
    '╚═╝  ╚═══╝╚══════╝╚═╝  ╚═╝   ╚═╝    ╚═════╝╚══════╝ ╚═════╝  ╚═════╝ ╚═════╝ '
  )
  echo
  for line in "${banner[@]}"; do
    printf '  \e[1;38;5;%sm%s\e[0m\n' "${colors[n]}" "$line"
    n=$((n + 1))
  done

  local w=76 dim=$'\e[2m' acc=$'\e[1;38;5;45m' mag=$'\e[1;38;5;213m' ylw=$'\e[1;33m' rst=$'\e[0m'
  local bar; bar=$(printf '─%.0s' $(seq 1 "$w"))
  # row "left plain" "left coloured" ["right plain" "right coloured"]
  row() {
    local LC_ALL=C.UTF-8 right=${3:-}
    local pad=$((w - 2 - ${#1} - ${#right}))
    (( pad < 1 )) && pad=1
    printf '  %s│%s %s%*s%s %s│%s\n' "$dim" "$rst" "$2" "$pad" '' "${4:-}" "$dim" "$rst"
  }
  echo
  printf '  %s╭%s╮%s\n' "$dim" "$bar" "$rst"
  local sub; sub=$(t h_sub)
  row "$sub" "${BD}${sub}${CL}" \
      "v${SCRIPT_VERSION}" "${acc}v${SCRIPT_VERSION}${rst}"
  row "Ubuntu 26.04 · Apache · PHP · PostgreSQL · Redis · Imaginary · OnlyOffice" \
      "${dim}Ubuntu 26.04 · Apache · PHP · PostgreSQL · Redis · Imaginary · OnlyOffice${rst}"
  row "" ""
  row "▸ powered by ${AUTHOR}" "${mag}▸${rst} ${dim}powered by${rst} ${mag}${AUTHOR}${rst}" \
      "${REPO_URL#https://}" "${dim}${REPO_URL#https://}${rst}"
  row "▸ buy me a coffee" "${mag}▸${rst} ${dim}buy me a coffee${rst}" \
      "${DONATE_URL#https://}" "${ylw}${DONATE_URL#https://}${rst}"
  printf '  %s╰%s╯%s\n\n' "$dim" "$bar" "$rst"
}

gen_pass() { # no pipes: avoids SIGPIPE failures under 'set -o pipefail'
  local p
  p=$(LC_ALL=C tr -dc 'A-Za-z0-9' < <(head -c 1024 /dev/urandom))
  printf '%s' "${p:0:${1:-24}}"
}

cancel() { kill -INT $$; }

# All dialogs: <OK> = next, <Back> = previous step (return 1), Esc = abort the installer.
_wt() { # run whiptail, map Esc (255) to abort
  local rc=0
  whiptail --backtitle "$APP LXC" "$@" 3>&1 1>&2 2>&3 || rc=$?
  [[ $rc -eq 255 ]] && cancel
  return "$rc"
}

ask() { # ask "Title" "Question" "default" -> stdout
  _wt --title "$1" --ok-button "$(t b_ok)" --cancel-button "$(t b_back)" \
    --inputbox "$2" 11 76 "$3"
}

menu() { # menu "Title" "Text" "default" tag desc ... -> stdout
  local title=$1 text=$2 def=$3; shift 3
  _wt --title "$title" --default-item "$def" \
    --ok-button "$(t b_ok)" --cancel-button "$(t b_back)" \
    --menu "$text" 20 78 10 "$@"
}

yesno_menu() { # yesno_menu "Title" "Text" "yes|no" -> stdout yes/no
  local title=$1 text=$2 def=${3:-yes}
  _wt --title "$title" --default-item "$def" \
    --ok-button "$(t b_ok)" --cancel-button "$(t b_back)" \
    --menu "$text" 18 78 2 yes "$(t b_yes)" no "$(t b_no)"
}

# wizard step1 step2 ... : each step returns 0 = next, 1 = back, 2 = skip (keep direction)
wizard() {
  local steps=("$@") i=0 dir=1 rc
  while (( i < ${#steps[@]} )); do
    rc=0; "${steps[i]}" || rc=$?
    case $rc in
      0) dir=1; i=$((i + 1)) ;;
      1) dir=-1; i=$((i - 1)) ;;
      *) i=$((i + dir)) ;;
    esac
    if (( i < 0 )); then i=0; dir=1; fi
  done
}

pick_storage() { # pick_storage <content> <title> <default> -> stdout
  local content=$1 title=$2 def=$3 items=() s t a
  while read -r s t a; do
    items+=("$s" "$(t storage_free "$t" "$((a / 1024 / 1024))")")
  done < <(pvesm status -content "$content" 2>/dev/null | awk 'NR>1 && $3=="active" {print $1, $2, $6}')
  [[ ${#items[@]} -gt 0 ]] || { msg_error "$(t e_no_storage "$content")"; exit 1; }
  [[ -n $def ]] || def=${items[0]}
  menu "$title" "$(t select_storage)" "$def" "${items[@]}"
}

# ---------- preflight ---------------------------------------------------------
preflight() {
  [[ $EUID -eq 0 ]] || { msg_error "$(t e_root)"; exit 1; }
  command -v pveversion >/dev/null || { msg_error "$(t e_notpve)"; exit 1; }
  command -v pct >/dev/null || { msg_error "$(t e_nopct)"; exit 1; }
  command -v whiptail >/dev/null || apt-get install -y whiptail >/dev/null
}

# ---------- settings ----------------------------------------------------------
# ---------- wizard steps ------------------------------------------------------
# helper: v=$(dialog) || return 1  -> keeps the old value when the user goes back
s_lang()     { choose_language; }
s_mode()     { local v; v=$(menu "$(t mode_title)" "$(t mode_text)" "${MODE:-default}" \
                 default "$(t mode_default "$CTID" "$CT_CORES" "$CT_RAM" "$CT_STORAGE")" \
                 custom  "$(t mode_custom)") || return 1; MODE=$v; }
custom()     { [[ $MODE == custom ]]; }
s_ctid()     { custom || return 2; local v; v=$(ask "$(t t_container)" "$(t q_ctid)" "$CTID") || return 1; CTID=$v; }
s_hostname() { custom || return 2; local v; v=$(ask "$(t t_container)" "$(t q_hostname)" "$CT_HOSTNAME") || return 1; CT_HOSTNAME=$v; }
s_cores()    { custom || return 2; local v; v=$(ask "$(t t_container)" "$(t q_cores)" "$CT_CORES") || return 1; CT_CORES=$v; }
s_ram()      { custom || return 2; local v; v=$(ask "$(t t_container)" "$(t q_ram)" "$CT_RAM") || return 1; CT_RAM=$v; }
s_swap()     { custom || return 2; local v; v=$(ask "$(t t_container)" "$(t q_swap)" "$CT_SWAP") || return 1; CT_SWAP=$v; }
s_storage()  { custom || return 2; local v; v=$(pick_storage rootdir "$(t t_sys_storage)" "$CT_STORAGE") || return 1; CT_STORAGE=$v; }
s_disk()     { custom || return 2; local v; v=$(ask "$(t t_container)" "$(t q_disk)" "$CT_DISK") || return 1; CT_DISK=$v; }
s_dstorage() { custom || return 2; local v; v=$(pick_storage rootdir "$(t t_data_storage)" "$DATA_STORAGE") || return 1; DATA_STORAGE=$v; }
s_dsize()    { custom || return 2; local v; v=$(ask "$(t t_data)" "$(t q_data_size)" "$DATA_SIZE") || return 1; DATA_SIZE=$v; }
s_dpath()    { custom || return 2; local v; v=$(ask "$(t t_data)" "$(t q_data_path)" "$DATA_PATH") || return 1; DATA_PATH=$v; }
s_tags()     { custom || return 2; local v; v=$(ask "$(t t_container)" "$(t q_tags)" "$CT_TAGS") || return 1; CT_TAGS=$v; }
s_bridge()   { custom || return 2; local v; v=$(ask "$(t t_network)" "$(t q_bridge)" "$CT_BRIDGE") || return 1; CT_BRIDGE=$v; }
s_ip()       { custom || return 2; local v; v=$(ask "$(t t_network)" "$(t q_ip)" "$CT_IP") || return 1; CT_IP=$v; }
s_gw()       { custom && [[ $CT_IP != dhcp ]] || return 2; local v; v=$(ask "$(t t_network)" "$(t q_gw)" "$CT_GW") || return 1; CT_GW=$v; }
s_dns()      { custom && [[ $CT_IP != dhcp ]] || return 2; local v; v=$(ask "$(t t_network)" "$(t q_dns)" "$CT_DNS") || return 1; CT_DNS=$v; }
s_version()  { custom || return 2; local v; v=$(ask "Nextcloud" "$(t q_version)" "$NC_VERSION") || return 1; NC_VERSION=$v; }
s_apass()    { custom || return 2; local v; v=$(ask "Nextcloud" "$(t q_admin_pass)" "$NC_ADMIN_PASS") || return 1; NC_ADMIN_PASS=$v; }
s_phone()    { custom || return 2; local v; v=$(ask "Nextcloud" "$(t q_phone)" "$NC_PHONE_REGION") || return 1; NC_PHONE_REGION=$v; }
s_upload()   { custom || return 2; local v; v=$(ask "Nextcloud" "$(t q_upload)" "$NC_UPLOAD_MAX") || return 1; NC_UPLOAD_MAX=$v; }
s_phpmem()   { custom || return 2; local v; v=$(ask "PHP" "$(t q_php_mem)" "$NC_PHP_MEMORY") || return 1; NC_PHP_MEMORY=$v; }
s_ffmpeg()   { custom || return 2; local v; v=$(yesno_menu "$(t t_video)" "$(t q_ffmpeg)" "$INSTALL_FFMPEG") || return 1; INSTALL_FFMPEG=$v; }
s_domain()   { local v; v=$(ask "Nextcloud" "$(t q_domain)" "$NC_DOMAIN") || return 1; NC_DOMAIN=$v; }
s_proxy()    { local v; v=$(ask "Nextcloud" "$(t q_proxy)" "$NC_PROXY_IP") || return 1; NC_PROXY_IP=$v; }
s_auser()    { local v; v=$(ask "Nextcloud" "$(t q_admin_user)" "$NC_ADMIN_USER") || return 1; NC_ADMIN_USER=$v; }
s_nclang() {
  local def=${NC_LANG_PICK:-${NC_LANGUAGE:-$UI_LANG}} v
  case $def in en|uk|ru|de|pl|fr|es|it|other) ;; *) def=other ;; esac
  v=$(menu "$(t t_nc_lang)" "$(t q_nc_lang)" "$def" \
    en "English" uk "Українська" ru "Русский" de "Deutsch" \
    pl "Polski" fr "Français" es "Español" it "Italiano" \
    other "$(t nc_lang_other)") || return 1
  NC_LANG_PICK=$v
  [[ $v == other ]] || NC_LANGUAGE=$v
}
s_nclang_code() {
  [[ $NC_LANG_PICK == other ]] || return 2
  local v; v=$(ask "$(t t_nc_lang)" "$(t q_nc_lang_code)" "$NC_LANGUAGE") || return 1; NC_LANGUAGE=$v
}
s_im() {
  local def=$IMAGINARY_MODE v
  if [[ -z $def ]]; then
    if [[ $INSTALL_IMAGINARY == yes ]]; then def=local; else def=none; fi
  fi
  v=$(menu "$(t t_imaginary_menu)" "$(t im_text)" "$def" \
    local "$(t im_local)" external "$(t im_external)" none "$(t im_none)") || return 1
  IMAGINARY_MODE=$v
}
s_im_url()   { [[ $IMAGINARY_MODE == external ]] || return 2; local v; v=$(ask "Imaginary" "$(t q_im_url)" "$IMAGINARY_URL") || return 1; IMAGINARY_URL=$v; }
s_oo()       { local v; v=$(yesno_menu "OnlyOffice" "$(t q_oo)" "$INSTALL_ONLYOFFICE") || return 1; INSTALL_ONLYOFFICE=$v; }
s_oo_domain(){ [[ $INSTALL_ONLYOFFICE == yes ]] || return 2; local v; v=$(ask "OnlyOffice" "$(t q_oo_domain "$OO_PORT")" "$OO_DOMAIN") || return 1; OO_DOMAIN=$v; }
s_oo_image() { custom && [[ $INSTALL_ONLYOFFICE == yes ]] || return 2; local v; v=$(ask "OnlyOffice" "$(t q_oo_image)" "$OO_IMAGE") || return 1; OO_IMAGE=$v; }
s_oo_port()  { custom && [[ $INSTALL_ONLYOFFICE == yes ]] || return 2; local v; v=$(ask "OnlyOffice" "$(t q_oo_port)" "$OO_PORT") || return 1; OO_PORT=$v; }
s_summary() {
  local none summary oo_val im_val
  none=$(t none)
  oo_val=$INSTALL_ONLYOFFICE
  [[ $INSTALL_ONLYOFFICE == yes && -n $OO_DOMAIN ]] && oo_val+=" (${OO_DOMAIN})"
  im_val=$IMAGINARY_MODE
  [[ $IMAGINARY_MODE == external ]] && im_val+=" (${IMAGINARY_URL})"
  summary="$(t sum_ct "$CTID" "$CT_HOSTNAME" "$CT_CORES" "$CT_RAM")
$(t sum_disks "$CT_STORAGE" "$CT_DISK" "$DATA_STORAGE" "$DATA_SIZE" "$DATA_PATH")
$(t sum_net "$CT_BRIDGE" "${CT_IP}${CT_GW:+ gw ${CT_GW}}")

$(t sum_nc "$NC_VERSION" "${NC_DOMAIN:-$none}" "${NC_PROXY_IP:-$none}")
$(t sum_admin "$NC_ADMIN_USER")
$(t sum_lang "$NC_LANGUAGE")
$(t sum_php_mem "$NC_PHP_MEMORY")
$(t sum_im "$im_val" "$INSTALL_FFMPEG")
$(t sum_oo "$oo_val")
$(t sum_auto)

$(t sum_q)"
  _wt --title "$(t t_summary)" --yes-button "$(t b_create)" --no-button "$(t b_back)" \
    --yesno "$summary" 23 80
}

collect_settings() {
  [[ -n $CTID ]] || CTID=$(pvesh get /cluster/nextid)
  [[ -n $CT_STORAGE ]] || CT_STORAGE=$(pvesm status -content rootdir 2>/dev/null | awk 'NR>1 && $3=="active" && !f {print $1; f=1}')
  [[ -n $DATA_STORAGE ]] || DATA_STORAGE=$CT_STORAGE
  [[ -n $NC_LANGUAGE ]] || NC_LANGUAGE=""
  MODE=${MODE:-default}
  wizard s_lang s_mode \
    s_ctid s_hostname s_cores s_ram s_swap s_storage s_disk s_dstorage s_dsize s_dpath s_tags \
    s_bridge s_ip s_gw s_dns s_version s_apass s_phone s_upload s_phpmem s_ffmpeg \
    s_domain s_proxy s_auser s_nclang s_nclang_code s_im s_im_url \
    s_oo s_oo_domain s_oo_image s_oo_port s_summary
}

validate() {
  [[ $CTID =~ ^[0-9]+$ ]] || { msg_error "$(t e_ctid "$CTID")"; exit 1; }
  local n
  for n in CT_CORES CT_RAM CT_SWAP CT_DISK DATA_SIZE; do
    [[ ${!n} =~ ^[0-9]+$ ]] || { msg_error "$(t e_num "$n" "${!n}")"; exit 1; }
  done
  if pct status "$CTID" &>/dev/null || qm status "$CTID" &>/dev/null; then
    msg_error "$(t e_inuse "$CTID")"; exit 1
  fi
  if [[ $CT_IP != dhcp ]]; then
    [[ $CT_IP =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] || { msg_error "$(t e_cidr)"; exit 1; }
    [[ -n $CT_GW ]] || { msg_error "$(t e_gw)"; exit 1; }
  fi
  [[ $NC_VERSION == latest || $NC_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { msg_error "$(t e_version "$NC_VERSION")"; exit 1; }
  [[ -n $NC_ADMIN_PASS ]] || NC_ADMIN_PASS=$(gen_pass 20)
  [[ -n $NC_LANGUAGE ]] || NC_LANGUAGE=${UI_LANG:-en}
  NC_PHP_MEMORY=${NC_PHP_MEMORY^^}
  [[ $NC_PHP_MEMORY =~ ^[0-9]+[MG]$ || $NC_PHP_MEMORY == -1 ]] || { msg_error "$(t e_php_mem "$NC_PHP_MEMORY")"; exit 1; }
  [[ $NC_LANGUAGE =~ ^[a-z]{2,3}(_[A-Za-z]{2,4})?$ ]] || { msg_error "$(t e_lang "$NC_LANGUAGE")"; exit 1; }
  if [[ -z $IMAGINARY_MODE ]]; then
    if [[ $INSTALL_IMAGINARY == yes ]]; then IMAGINARY_MODE=local; else IMAGINARY_MODE=none; fi
  fi
  case $IMAGINARY_MODE in
    local) IMAGINARY_URL="http://127.0.0.1:9000" ;;
    none)  IMAGINARY_URL="" ;;
    external)
      IMAGINARY_URL=${IMAGINARY_URL%/}
      [[ $IMAGINARY_URL =~ ^https?://[^/[:space:]]+$ ]] \
        || { msg_error "$(t e_im_url "$IMAGINARY_URL")"; exit 1; } ;;
    *) msg_error "$(t e_im_mode)"; exit 1 ;;
  esac
  [[ $INSTALL_ONLYOFFICE == yes ]] || INSTALL_ONLYOFFICE=no
  if [[ $INSTALL_ONLYOFFICE == yes ]]; then
    OO_DOMAIN=${OO_DOMAIN#http://}; OO_DOMAIN=${OO_DOMAIN#https://}; OO_DOMAIN=${OO_DOMAIN%%/*}
    [[ -z $OO_DOMAIN || $OO_DOMAIN =~ ^[A-Za-z0-9.-]+$ ]] || { msg_error "$(t e_oo_domain "$OO_DOMAIN")"; exit 1; }
    [[ $OO_PORT =~ ^[0-9]+$ && $OO_PORT -ge 1 && $OO_PORT -le 65535 && $OO_PORT -ne 80 && $OO_PORT -ne 9000 ]] \
      || { msg_error "$(t e_oo_port "$OO_PORT")"; exit 1; }
    [[ -n $OO_JWT_SECRET ]] || OO_JWT_SECRET=$(gen_pass 32)
    if (( CT_RAM < 6144 )); then
      msg_warn "$(t w_oo_ram "$CT_RAM" 6144)"
      CT_RAM=6144
    fi
    if (( CT_DISK < 24 )); then
      msg_warn "$(t w_oo_disk "$CT_DISK" 24)"
      CT_DISK=24
    fi
  fi

  # tags: lowercase, ',' or ' ' -> ';', only [a-z0-9_+.-], add imaginary if used
  CT_TAGS=$(tr '[:upper:], ' '[:lower:];;' <<<"$CT_TAGS" | tr -cd 'a-z0-9_+.;-' | tr -s ';')
  CT_TAGS=${CT_TAGS#;}; CT_TAGS=${CT_TAGS%;}
  if [[ $IMAGINARY_MODE != none && ";$CT_TAGS;" != *";imaginary;"* ]]; then
    CT_TAGS+="${CT_TAGS:+;}imaginary"
  fi
  if [[ $INSTALL_ONLYOFFICE == yes && ";$CT_TAGS;" != *";onlyoffice;"* ]]; then
    CT_TAGS+="${CT_TAGS:+;}onlyoffice"
  fi
  [[ -n $CT_TAGS ]] || CT_TAGS=nextcloud
}

# ---------- template ----------------------------------------------------------
get_template() {
  msg_info "$(t i_tpl_update)"
  pveam update >/dev/null || true
  TEMPLATE_STORAGE=$(pvesm status -content vztmpl | awk 'NR>1 && $3=="active" && !f {print $1; f=1}')
  [[ -n $TEMPLATE_STORAGE ]] || { msg_error "$(t e_tpl_storage)"; exit 1; }
  TEMPLATE=$(pveam available --section system | awk '/ubuntu-26\.04-standard_.*_amd64/ {print $2}' | sort -V | tail -1)
  [[ -n $TEMPLATE ]] || { msg_error "$(t e_tpl_notfound)"; exit 1; }
  if ! pveam list "$TEMPLATE_STORAGE" | grep -q "$TEMPLATE"; then
    msg_info "$(t i_tpl_download "$TEMPLATE")"
    pveam download "$TEMPLATE_STORAGE" "$TEMPLATE" >/dev/null
  fi
  msg_ok "$(t ok_tpl "$TEMPLATE")"
}

# ---------- container ---------------------------------------------------------
create_ct() {
  local net="name=eth0,bridge=${CT_BRIDGE}"
  if [[ $CT_IP == dhcp ]]; then net+=",ip=dhcp"; else net+=",ip=${CT_IP},gw=${CT_GW}"; fi

  local features="nesting=1"
  [[ $IMAGINARY_MODE == local || $INSTALL_ONLYOFFICE == yes ]] && features+=",keyctl=1"

  local args=(
    --hostname "$CT_HOSTNAME" --ostype ubuntu --unprivileged 1 --features "$features"
    --cores "$CT_CORES" --memory "$CT_RAM" --swap "$CT_SWAP"
    --rootfs "${CT_STORAGE}:${CT_DISK}"
    --mp0 "${DATA_STORAGE}:${DATA_SIZE},mp=${DATA_PATH},backup=1"
    --net0 "$net" --timezone "$CT_TZ" --onboot 1 --tags "$CT_TAGS"
  )
  [[ -n $CT_DNS ]] && args+=(--nameserver "$CT_DNS")

  msg_info "$(t i_create "$CTID")"
  pct create "$CTID" "${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE}" "${args[@]}" >/dev/null
  msg_ok "$(t ok_created "$CTID")"

  msg_info "$(t i_start "$CTID")"
  pct start "$CTID"
  for _ in {1..30}; do
    if pct exec "$CTID" -- getent hosts archive.ubuntu.com &>/dev/null; then
      msg_ok "$(t ok_net)"; return
    fi
    sleep 2
  done
  msg_error "$(t e_net)"; exit 1
}

# ---------- installer (runs inside the container) -----------------------------
write_installer() {
  cat >"$1" <<'INSTALL'
#!/usr/bin/env bash
# shellcheck disable=SC2154  # variables come from nc-install.env
set -Eeuo pipefail
# shellcheck disable=SC1091
source /root/nc-install.env
export DEBIAN_FRONTEND=noninteractive
LOGF=/var/log/nextcloud-install.log
: >"$LOGF"
chmod 600 "$LOGF"   # occ output contains secrets (e.g. the OnlyOffice JWT)

# shellcheck disable=SC2059
tr_()  { local f=$1; shift; printf -- "$f" "$@"; }
warn() { printf '   \e[33m!\e[m %s\n' "$*"; }
occ()  { sudo -u www-data php /var/www/nextcloud/occ "$@"; }
APT=(apt-get -y -o Dpkg::Progress-Fancy=0 -o Dpkg::Use-Pty=0 -o Dpkg::Options::=--force-confold)

# run_step "label" function|command...  -> spinner, timer and the current log line; exits on failure
# run_soft "label" function|command...  -> same, but only returns the exit code
_spin() {
  local label=$1 pid=$2 start=$SECONDS frames='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏' i=0 last cols
  cols=${TERM_COLS:-$(tput cols 2>/dev/null || echo 80)}
  while kill -0 "$pid" 2>/dev/null; do
    last=$(tail -n 1 "$LOGF" 2>/dev/null | tr -d '\r\t' | sed 's/\x1b\[[0-9;]*m//g')
    local head; head=$(printf '%s %s %3ds' "${frames:i%10:1}" "$label" $((SECONDS - start)))
    local room=$(( cols - ${#head} - 6 ))
    (( room < 0 )) && room=0
    printf '\r\e[K   \e[36m%s\e[m \e[2m%s\e[m' "$head" "${last:0:room}"
    i=$((i + 1)); sleep 0.2
  done
}
_run() {
  local soft=$1 label=$2; shift 2
  local start=$SECONDS rc=0
  echo "===== $label =====" >>"$LOGF"
  "$@" >>"$LOGF" 2>&1 &
  local pid=$!
  _spin "$label" "$pid"
  wait "$pid" || rc=$?
  if [[ $rc -eq 0 ]]; then
    printf '\r\e[K   \e[32m✔\e[m %s \e[2m(%ds)\e[m\n' "$label" $((SECONDS - start))
  elif [[ $soft == 1 ]]; then
    printf '\r\e[K   \e[33m!\e[m %s \e[2m(%ds)\e[m\n' "$label" $((SECONDS - start))
  else
    printf '\r\e[K   \e[31m✖\e[m %s\n' "$label"
    printf '%s\n' "$(tr_ "$T_E_step" "$LOGF")"
    tail -n 25 "$LOGF" | sed 's/^/     /'
    exit "$rc"
  fi
  return "$rc"
}
run_step() { _run 0 "$@"; }
run_soft() { _run 1 "$@"; }

# ---------------------------------------------------------------- steps
step_locale() {
  apt-get update
  "${APT[@]}" install locales
  locale-gen en_US.UTF-8
  update-locale LANG=en_US.UTF-8
}
step_upgrade() { "${APT[@]}" full-upgrade; }
step_packages() {
  # postgresql-common first: its pg_lsclusters is needed by postgresql's debconf script
  "${APT[@]}" install postgresql-common
  "${APT[@]}" install \
    apache2 libapache2-mod-php \
    php php-cli php-pgsql php-gd php-curl php-mbstring php-intl php-gmp php-bcmath \
    php-xml php-zip php-imagick php-redis php-apcu php-bz2 \
    postgresql redis-server \
    unzip curl sudo cron ca-certificates unattended-upgrades
  local extra
  extra=$(apt-cache search --names-only '^libmagickcore-.*-extra$' | awk 'NR==1 {print $1}')
  if [[ -n $extra ]]; then "${APT[@]}" install "$extra"; fi
  if [[ $INSTALL_FFMPEG == yes ]]; then "${APT[@]}" install ffmpeg; fi
}
step_php() {
  cat >"/etc/php/$PHPV/mods-available/nextcloud.ini" <<EOF
memory_limit = ${NC_PHP_MEMORY}
upload_max_filesize = ${NC_UPLOAD_MAX}
post_max_size = ${NC_UPLOAD_MAX}
max_execution_time = 3600
max_input_time = 3600
output_buffering = 0
date.timezone = ${CT_TZ_NAME}
; PCRE JIT cannot allocate executable memory in an unprivileged LXC (AppArmor)
pcre.jit = 0
opcache.enable = 1
opcache.interned_strings_buffer = 32
opcache.memory_consumption = 256
opcache.max_accelerated_files = 20000
opcache.revalidate_freq = 60
apc.enable_cli = 1
EOF
  phpenmod -v "$PHPV" nextcloud
}
step_db() {
  sudo -u postgres psql -qv ON_ERROR_STOP=1 -c "CREATE USER nextcloud WITH PASSWORD '${DB_PASS}';"
  sudo -u postgres createdb -O nextcloud -T template0 -E UTF8 nextcloud
}
# 'latest' -> exact version number (highest nextcloud-X.Y.Z.zip in the releases index)
resolve_nc_version() {
  if [[ $NC_VERSION == latest ]]; then
    local v
    v=$(curl -fsSL https://download.nextcloud.com/server/releases/ 2>/dev/null \
        | grep -oE 'nextcloud-[0-9]+\.[0-9]+\.[0-9]+\.zip' | sed 's/nextcloud-//; s/\.zip//' | sort -uV | tail -n 1) || true
    [[ -n $v ]] && NC_VERSION=$v
  fi
  return 0
}
step_download() {
  local zip expected actual
  if [[ $NC_VERSION == latest ]]; then zip=latest.zip; else zip="nextcloud-${NC_VERSION}.zip"; fi
  cd /tmp
  curl -fSL --progress-bar -o "$zip" "https://download.nextcloud.com/server/releases/${zip}" 2>&1 | tr '\r' '\n'
  curl -fsSLO "https://download.nextcloud.com/server/releases/${zip}.sha256"
  # compare only the hash: the .sha256 file may name a different file (e.g. for latest.zip)
  expected=$(awk 'NR==1 {print $1}' "${zip}.sha256")
  actual=$(sha256sum "$zip" | awk '{print $1}')
  if [[ -z $expected || $expected != "$actual" ]]; then
    echo "$(tr_ "$T_E_sha" "$zip") (expected '$expected', got '$actual')"
    return 1
  fi
  echo "unzip $zip"
  unzip -q "$zip" -d /var/www/
  rm -f "$zip" "${zip}.sha256"
  mkdir -p "$DATA_PATH"
  chown -R www-data:www-data /var/www/nextcloud "$DATA_PATH"
  chmod 750 "$DATA_PATH"
}
step_apache() {
  cat >/etc/apache2/sites-available/nextcloud.conf <<EOF
<VirtualHost *:80>
  ServerName ${NC_DOMAIN:-localhost}
  DocumentRoot /var/www/nextcloud
  # large/slow uploads: no body size limit (Apache 2.4.53+ defaults to 1 GiB) and long timeouts
  LimitRequestBody 0
  Timeout 3600
  <IfModule reqtimeout_module>
    RequestReadTimeout header=20-40,MinRate=500 body=0
  </IfModule>
  <Directory /var/www/nextcloud/>
    Require all granted
    AllowOverride All
    Options FollowSymLinks MultiViews
    <IfModule mod_dav.c>
      Dav off
    </IfModule>
  </Directory>
</VirtualHost>
EOF
  a2dissite -q 000-default
  a2ensite -q nextcloud
  a2enmod -q rewrite headers env dir mime remoteip setenvif
  # Ubuntu runs apache2 with ProcSubset=pid, which hides /proc/cpuinfo, /proc/meminfo,
  # /proc/loadavg from PHP -> "Unknown Processor" and empty stats in Nextcloud's server info.
  # Allow the non-process /proc files again; other hardening (ProtectProc=invisible etc.) stays.
  mkdir -p /etc/systemd/system/apache2.service.d
  cat >/etc/systemd/system/apache2.service.d/nextcloud-proc.conf <<'EOF'
[Service]
ProcSubset=all
EOF
  systemctl daemon-reload
  systemctl restart apache2
}
step_ncinstall() {
  occ maintenance:install -n \
    --database pgsql --database-host localhost --database-name nextcloud \
    --database-user nextcloud --database-pass "$DB_PASS" \
    --admin-user "$NC_ADMIN_USER" --admin-pass "$NC_ADMIN_PASS" \
    --data-dir "$DATA_PATH"
}
step_config() {
  occ config:system:set trusted_domains 0 --value=localhost
  occ config:system:set trusted_domains 1 --value="$CT_IPADDR"
  if [[ -n $NC_DOMAIN ]]; then
    occ config:system:set trusted_domains 2 --value="$NC_DOMAIN"
    occ config:system:set overwrite.cli.url --value="https://${NC_DOMAIN}"
    occ config:system:set overwritehost --value="$NC_DOMAIN"
  fi
  # like the production instance: trash kept at least 7 and at most 14 days, log only errors
  occ config:system:set trashbin_retention_obligation --value="7, 14"
  occ config:system:set loglevel --value=3 --type=integer
  if [[ -n $NC_PROXY_IP ]]; then
    occ config:system:set trusted_proxies 0 --value="$NC_PROXY_IP"
    occ config:system:set overwriteprotocol --value=https
  fi
  # caching like the proven production setup: APCu for the local cache, Redis only for file locking
  occ config:system:set memcache.local --value='\OC\Memcache\APCu'
  occ config:system:set filelocking.enabled --value=true --type=boolean
  occ config:system:set memcache.locking --value='\OC\Memcache\Redis'
  occ config:system:set redis host --value=localhost
  occ config:system:set redis port --value=6379 --type=integer
  occ config:system:set maintenance_window_start --value=1 --type=integer
  # temp files on the data volume, not in /tmp (tmpfs = container RAM)
  mkdir -p "${DATA_PATH}/tmp" && chown www-data:www-data "${DATA_PATH}/tmp" && chmod 750 "${DATA_PATH}/tmp"
  occ config:system:set tempdirectory --value="${DATA_PATH}/tmp"
  # Snowflake IDs (Nextcloud 33+): unique server id 0..1023, derived from the container ID
  occ config:system:set serverid --value=$(( SERVER_ID % 1024 )) --type=integer
  if [[ -n $NC_PHONE_REGION ]]; then occ config:system:set default_phone_region --value="$NC_PHONE_REGION"; fi
  # interface language and date/number formats (users can override both in personal settings)
  local locale
  case $NC_LANGUAGE in
    en) locale=en_GB ;; uk) locale=uk_UA ;; ru) locale=ru_RU ;; de) locale=de_DE ;;
    pl) locale=pl_PL ;; fr) locale=fr_FR ;; es) locale=es_ES ;; it) locale=it_IT ;;
    *_*) locale=$NC_LANGUAGE ;; *) locale="" ;;
  esac
  occ config:system:set default_language --value="$NC_LANGUAGE"
  if [[ -n $locale ]]; then occ config:system:set default_locale --value="$locale"; fi
}
step_cron() {
  occ background:cron
  # flock: never two cron.php at once (parallel runs collide in the DB, e.g. "duplicate key ... class_index")
  echo "*/5 * * * * flock -n /tmp/nextcloud-cron.lock php -f /var/www/nextcloud/cron.php" | crontab -u www-data -
  systemctl enable --now cron
}
step_docker() {
  "${APT[@]}" install docker.io
  systemctl enable --now docker
}
step_imaginary_local() {
  docker pull nextcloud/aio-imaginary:latest
  docker run -d --name imaginary --restart always -p 127.0.0.1:9000:9000 --cap-add=SYS_NICE \
    nextcloud/aio-imaginary:latest -concurrency 50 -enable-url-source -return-size
}
step_imaginary_cfg() {
  occ config:system:set preview_imaginary_url --value="$IMAGINARY_URL"
}
# Preview providers, set for every install (with or without Imaginary):
#  - photos: Imaginary (JPEG/PNG/GIF/WebP/HEIC/TIFF/SVG/PDF) or the built-in PHP providers
#  - HEIC/HEIF (iPhone photos) also through Imagick when Imaginary is off or down
#  - video (MP4/MOV/MKV/AVI... incl. iPhone HEVC .mov): ffmpeg + the Movie provider
step_previews() {
  local p list=()
  if [[ $IMAGINARY_MODE != none ]]; then
    list+=(Imaginary ImaginaryPDF)
  else
    list+=(PNG JPEG GIF BMP XBitmap WebP)
  fi
  list+=(HEIC TXT MarkDown MP3 OpenDocument Krita)
  if command -v ffmpeg >/dev/null; then
    list+=(Movie MP4 MKV)
    occ config:system:set preview_ffmpeg_path --value="$(command -v ffmpeg)"
  fi
  occ config:system:delete enabledPreviewProviders || true
  local i=0
  for p in "${list[@]}"; do
    occ config:system:set enabledPreviewProviders "$i" --value="OC\\Preview\\$p"
    i=$((i + 1))
  done
}
wait_imaginary() {
  for _ in $(seq 1 15); do
    if curl -fsS -m 3 "${IMAGINARY_URL}/health"; then return 0; fi
    sleep 2
  done
  return 1
}
step_oo_start() {
  docker pull "$OO_IMAGE"
  mkdir -p /opt/onlyoffice/{data,logs,lib,db}
  docker run -d --name onlyoffice --restart always \
    -p "${OO_PORT}:80" \
    -e JWT_ENABLED=true -e JWT_SECRET="$OO_JWT_SECRET" -e JWT_HEADER="$OO_JWT_HEADER" \
    -e ALLOW_PRIVATE_IP_ADDRESS=true \
    -v /opt/onlyoffice/data:/var/www/onlyoffice/Data \
    -v /opt/onlyoffice/logs:/var/log/onlyoffice \
    -v /opt/onlyoffice/lib:/var/lib/onlyoffice \
    -v /opt/onlyoffice/db:/var/lib/postgresql \
    "$OO_IMAGE"
}
wait_onlyoffice() {
  for _ in $(seq 1 150); do  # up to ~10 minutes (first start builds fonts/caches)
    if [[ $(curl -fsS -m 3 "http://127.0.0.1:${OO_PORT}/healthcheck" 2>/dev/null) == true ]]; then
      # cache dir for the 'sharp' image library (otherwise EACCES in docservice log)
      docker exec onlyoffice bash -c 'mkdir -p /var/www/onlyoffice/documentserver/.cache && chown -R ds:ds /var/www/onlyoffice/documentserver/.cache' || true
      return 0
    fi
    echo "healthcheck: waiting..."
    sleep 4
  done
  return 1
}
step_oo_app() {
  occ app:install onlyoffice || occ app:enable onlyoffice
  # Proven setup behind a reverse proxy: every address points to the public domains.
  #   ONLYOFFICE Docs address          -> https://<OO_DOMAIN>/   (browser)
  #   ... for internal server requests -> https://<OO_DOMAIN>/   (Nextcloud -> OnlyOffice, same as browser)
  #   server address for OnlyOffice    -> https://<NC_DOMAIN>/   (OnlyOffice -> Nextcloud)
  # Without domains the LXC IP is used for both sides.
  local storage_url="http://${CT_IPADDR}/"
  if [[ -n $NC_DOMAIN ]]; then storage_url="https://${NC_DOMAIN}/"; fi
  occ config:app:set onlyoffice DocumentServerUrl         --value="$OO_PUBLIC_URL"
  occ config:app:set onlyoffice DocumentServerInternalUrl --value="$OO_PUBLIC_URL"
  occ config:app:set onlyoffice StorageUrl                --value="$storage_url"
  occ config:app:set onlyoffice jwt_secret                --value="$OO_JWT_SECRET"
  occ config:app:set onlyoffice jwt_header                --value="$OO_JWT_HEADER"
}
wait_oo_connected() {
  # the healthcheck can say 'true' before all services are ready: retry the app check
  # probe the public URL with curl first: a failed 'occ --check' is written to the Nextcloud log as an
  # error (e.g. 502 while the proxy/OnlyOffice is not ready yet), a failed curl is not
  for _ in $(seq 1 40); do   # up to ~10 minutes
    if [[ $(curl -fsS -m 5 "${OO_PUBLIC_URL}healthcheck" 2>/dev/null) == true ]] \
       && occ onlyoffice:documentserver --check; then
      return 0
    fi
    echo "waiting for ${OO_PUBLIC_URL}healthcheck ..."
    sleep 15
  done
  return 1
}
# fallback: keep retrying in the background (every 2 min) until the check passes, then remove itself
oo_retry_job() {
  cat >/usr/local/bin/nc-onlyoffice-check <<EOF
#!/bin/sh
# only ask Nextcloud once OnlyOffice answers through its public URL (keeps the Nextcloud log clean)
[ "\$(curl -fsS -m 5 '${OO_PUBLIC_URL}healthcheck' 2>/dev/null)" = "true" ] || exit 0
if sudo -u www-data php /var/www/nextcloud/occ onlyoffice:documentserver --check >/dev/null 2>&1; then
  rm -f /etc/cron.d/nc-onlyoffice-check /usr/local/bin/nc-onlyoffice-check
fi
EOF
  chmod 755 /usr/local/bin/nc-onlyoffice-check
  echo "*/2 * * * * root /usr/local/bin/nc-onlyoffice-check" >/etc/cron.d/nc-onlyoffice-check
}
step_dbmaint() {
  occ db:add-missing-indices
  # runs the pending mimetype migrations (otherwise "Mimetype migrations available" in Overview);
  # its harmless "Preview migration skipped" warnings are cleared from the log in step_finish
  occ maintenance:repair --include-expensive
  # AppAPI (external Ex-Apps) needs a separate Docker deploy daemon; disable it until it is wanted
  # (otherwise "AppAPI deploy daemon is not registered" in Overview). Enable later: occ app:enable app_api
  occ app:disable app_api || true
}
step_logclear() {
  # "Clear Log" app by Dmytro Chausov: a button on Administration settings -> Logging that empties nextcloud.log
  local tmp; tmp=$(mktemp)
  base64 -d >"$tmp" <<'LOGCLEAR'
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
AgUKFChQoEBBy+H/Aal/xRoAWAIA
LOGCLEAR
  rm -rf /var/www/nextcloud/apps/logclear
  tar xzf "$tmp" -C /var/www/nextcloud/apps && rm -f "$tmp"
  chown -R www-data:www-data /var/www/nextcloud/apps/logclear
  occ app:enable logclear
}
step_upgrades() { dpkg-reconfigure -f noninteractive unattended-upgrades; }
step_finish() {
  cat >/root/nextcloud-credentials.txt <<EOF
Nextcloud admin user: ${NC_ADMIN_USER}
Nextcloud admin pass: ${NC_ADMIN_PASS}
PostgreSQL db/user:   nextcloud / nextcloud
PostgreSQL password:  ${DB_PASS}
Data directory:       ${DATA_PATH}
EOF
  if [[ $INSTALL_ONLYOFFICE == yes ]]; then
    cat >>/root/nextcloud-credentials.txt <<EOF
OnlyOffice URL:       ${OO_PUBLIC_URL}
OnlyOffice JWT:       ${OO_JWT_SECRET}
OnlyOffice JWT hdr:   ${OO_JWT_HEADER}
EOF
  fi
  chmod 600 /root/nextcloud-credentials.txt
  # first background-job run right away (otherwise "last job ran 56 years ago" until cron fires)
  sudo -u www-data flock -w 300 /tmp/nextcloud-cron.lock php -f /var/www/nextcloud/cron.php || true
  # start with a clean Nextcloud log: the install steps only leave harmless warnings there
  : >"${DATA_PATH}/nextcloud.log"
  # Proxmox console: log in as root automatically (same as community-scripts); SSH still asks for a password
  if [[ $CT_AUTOLOGIN == yes ]]; then
    mkdir -p /etc/systemd/system/container-getty@1.service.d
    cat >/etc/systemd/system/container-getty@1.service.d/override.conf <<'GETTY'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --noclear --keep-baud tty%I 115200,38400,9600 $TERM
GETTY
    systemctl daemon-reload
    systemctl restart container-getty@1.service || true
  fi
  "${APT[@]}" autoremove
  apt-get -y clean
}

# ---------------------------------------------------------------- run
CT_IPADDR=$(hostname -I | awk '{print $1}')
if [[ -n $OO_DOMAIN ]]; then OO_PUBLIC_URL="https://${OO_DOMAIN}/"; else OO_PUBLIC_URL="http://${CT_IPADDR}:${OO_PORT}/"; fi

run_step "$T_L_locale"   step_locale
run_step "$T_L_upgrade"  step_upgrade
run_step "$T_L_pkgs"     step_packages
PHPV=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
PHP_FULL=$(php -r 'echo PHP_VERSION;' | cut -d- -f1)
PG_FULL=$(psql --version | awk '{print $3}')
APACHE_FULL=$(apache2 -v 2>/dev/null | sed -n 's|^Server version: Apache/\([0-9.]*\).*|\1|p') || true
resolve_nc_version
run_step "$(tr_ "$T_L_php" "$PHP_FULL")"   step_php
run_step "$T_L_db $PG_FULL"                step_db
run_step "$(tr_ "$T_L_dl" "$NC_VERSION")"  step_download
run_step "$T_L_apache $APACHE_FULL" step_apache
run_step "$T_L_ncinst $NC_VERSION" step_ncinstall
run_step "$T_L_cfg"      step_config
run_step "$T_L_cron"     step_cron

if [[ $IMAGINARY_MODE == local || $INSTALL_ONLYOFFICE == yes ]]; then
  run_step "$T_L_docker" step_docker
fi
if [[ $IMAGINARY_MODE == local ]]; then
  run_step "$T_L_im_local" step_imaginary_local
fi
if [[ $IMAGINARY_MODE != none ]]; then
  if ! run_soft "$(tr_ "$T_L_im" "$IMAGINARY_URL" "$IMAGINARY_MODE")" wait_imaginary; then
    if [[ $IMAGINARY_MODE == local ]]; then warn "$T_W_im_local"; else warn "$(tr_ "$T_W_im_ext" "$IMAGINARY_URL")"; fi
  fi
  run_step "$T_L_cfg (Imaginary)" step_imaginary_cfg
fi
run_step "$T_L_cfg (previews)" step_previews

if [[ $INSTALL_ONLYOFFICE == yes ]]; then
  run_step "$(tr_ "$T_L_oo" "$OO_IMAGE" "$OO_PORT")" step_oo_start
  run_soft "$T_L_oo_wait" wait_onlyoffice || warn "$T_W_oo_health"
  if run_soft "$T_L_oo_app" step_oo_app; then
    if ! run_soft "$T_L_oo_check" wait_oo_connected; then
      oo_retry_job
      if [[ -n $OO_DOMAIN ]]; then warn "$(tr_ "$T_W_oo_proxy" "$OO_DOMAIN")"; else warn "$T_W_oo_wait"; fi
    fi
  else
    warn "$T_W_oo_app"
  fi
fi

run_step "$T_L_dbmaint"  step_dbmaint
if [[ $INSTALL_LOGCLEAR == yes ]]; then
  run_soft "$T_L_logclear" step_logclear || warn "$T_L_logclear: failed"
fi
run_step "$T_L_upgrades" step_upgrades
run_step "$T_L_finish"   step_finish
rm -f /root/nc-install.env /root/nc-install.sh
INSTALL
}

run_installer() {
  local tmpdir; tmpdir=$(mktemp -d)
  local tzname
  if [[ $CT_TZ == host ]]; then
    tzname=$(timedatectl show -p Timezone --value 2>/dev/null || echo UTC)
  else
    tzname=$CT_TZ
  fi

  write_installer "$tmpdir/nc-install.sh"
  {
    printf 'NC_VERSION=%q\n'        "$NC_VERSION"
    printf 'NC_DOMAIN=%q\n'         "$NC_DOMAIN"
    printf 'NC_PROXY_IP=%q\n'       "$NC_PROXY_IP"
    printf 'NC_ADMIN_USER=%q\n'     "$NC_ADMIN_USER"
    printf 'NC_ADMIN_PASS=%q\n'     "$NC_ADMIN_PASS"
    printf 'NC_PHONE_REGION=%q\n'   "$NC_PHONE_REGION"
    printf 'NC_UPLOAD_MAX=%q\n'     "$NC_UPLOAD_MAX"
    printf 'NC_PHP_MEMORY=%q\n'     "$NC_PHP_MEMORY"
    printf 'NC_LANGUAGE=%q\n'       "$NC_LANGUAGE"
    printf 'SERVER_ID=%q\n'         "$CTID"
    printf 'DATA_PATH=%q\n'         "$DATA_PATH"
    printf 'DB_PASS=%q\n'           "$(gen_pass 32)"
    printf 'IMAGINARY_MODE=%q\n'    "$IMAGINARY_MODE"
    printf 'IMAGINARY_URL=%q\n'     "$IMAGINARY_URL"
    printf 'INSTALL_ONLYOFFICE=%q\n' "$INSTALL_ONLYOFFICE"
    printf 'OO_IMAGE=%q\n'          "$OO_IMAGE"
    printf 'OO_DOMAIN=%q\n'         "$OO_DOMAIN"
    printf 'OO_PORT=%q\n'           "$OO_PORT"
    printf 'OO_JWT_SECRET=%q\n'     "$OO_JWT_SECRET"
    printf 'OO_JWT_HEADER=%q\n'     "$OO_JWT_HEADER"
    printf 'INSTALL_FFMPEG=%q\n'    "$INSTALL_FFMPEG"
    printf 'INSTALL_LOGCLEAR=%q\n'  "$INSTALL_LOGCLEAR"
    printf 'CT_AUTOLOGIN=%q\n'      "$CT_AUTOLOGIN"
    printf 'CT_TZ_NAME=%q\n'        "$tzname"
    printf 'TERM_COLS=%q\n'         "$(tput cols 2>/dev/null || echo 80)"
    local k
    for k in L_locale L_upgrade L_pkgs L_php L_db L_dl L_apache L_ncinst L_cfg L_cron L_docker \
             L_im_local L_im W_im_local W_im_ext L_oo W_oo_health L_oo_app L_oo_conn \
             W_oo_proxy W_oo_wait W_oo_app L_dbmaint L_upgrades E_sha \
             L_oo_wait L_oo_check L_finish L_logclear E_step; do
      local -n _d="I18N_${UI_LANG:-en}"
      printf 'T_%s=%q\n' "$k" "${_d[$k]:-${I18N_en[$k]}}"
    done
  } >"$tmpdir/nc-install.env"

  pct push "$CTID" "$tmpdir/nc-install.sh" /root/nc-install.sh --perms 700
  pct push "$CTID" "$tmpdir/nc-install.env" /root/nc-install.env --perms 600
  rm -rf "$tmpdir"

  msg_info "$(t i_install)"
  if ! pct exec "$CTID" -- env LANG=C.UTF-8 LC_ALL=C.UTF-8 bash /root/nc-install.sh; then
    msg_error "$(t e_install "$CTID")"
    printf '   %s %spct exec %s -- cat /var/log/nextcloud-install.log%s\n' "$(t f_log)" "$YW" "$CTID" "$CL" >&2
    printf '   %s  %spct stop %s; pct destroy %s --purge%s\n' "$(t hint_destroy)" "$YW" "$CTID" "$CTID" "$CL" >&2
    trap - ERR
    exit 1
  fi
  msg_ok "$(t ok_installed)"
}

# ---------- Proxmox notes -----------------------------------------------------
set_notes() {
  local ip=$1 ver php pg apv rdv url
  ver=$(pct exec "$CTID" -- sudo -u www-data php /var/www/nextcloud/occ status --output=json 2>/dev/null \
        | sed -n 's/.*"versionstring":"\([^"]*\)".*/\1/p')
  php=$(pct exec "$CTID" -- php -r 'echo PHP_VERSION;' 2>/dev/null | cut -d- -f1); php=${php:-?}
  pg=$(pct exec "$CTID" -- bash -c "psql --version | awk '{print \$3}'" 2>/dev/null); pg=${pg:-?}
  apv=$(pct exec "$CTID" -- bash -c "apache2 -v | sed -n 's|^Server version: Apache/\([0-9.]*\).*|\1|p'" 2>/dev/null); apv=${apv:-?}
  rdv=$(pct exec "$CTID" -- bash -c "redis-server --version | grep -oE 'v=[0-9.]+' | cut -d= -f2" 2>/dev/null); rdv=${rdv:-?}
  VERSIONS="Nextcloud ${ver:-?} · PHP ${php} · PostgreSQL ${pg} · Apache ${apv} · Redis ${rdv}"
  if [[ -n $NC_DOMAIN ]]; then url="https://${NC_DOMAIN}"; else url="http://${ip}"; fi
  local badge="https://img.shields.io/badge"
  local oo_html=""
  if [[ $INSTALL_ONLYOFFICE == yes ]]; then
    local oo_url="http://${ip}:${OO_PORT}"
    # shields.io: '-' separates fields, so a literal '-' must be '--' and '_' must be '__'
    local oo_label=${OO_DOMAIN:-port ${OO_PORT}}
    oo_label=${oo_label//_/__}; oo_label=${oo_label//-/--}; oo_label=${oo_label// /_}
    [[ -n $OO_DOMAIN ]] && oo_url="https://${OO_DOMAIN}"
    oo_html="
  <p><a href=\"${oo_url}/welcome/\" target=\"_blank\"><img src=\"${badge}/OnlyOffice-${oo_label}-FF6F3D?style=flat&logo=onlyoffice&logoColor=white\"/></a></p>"
  fi

  pct set "$CTID" --description "<div align=\"center\">
  <a href=\"${url}\" target=\"_blank\"><img src=\"https://cdn.jsdelivr.net/gh/selfhst/icons/png/nextcloud.png\" width=\"110\"/></a>
  <h2 style=\"font-size: 24px; margin: 16px 0;\">Nextcloud LXC</h2>
  <p><a href=\"${url}\" target=\"_blank\"><img src=\"${badge}/Open-Nextcloud-0082C9?style=for-the-badge&logo=nextcloud&logoColor=white\"/></a></p>
  <p>
    <img src=\"${badge}/Nextcloud-${ver:-?}-0082C9?style=flat&logo=nextcloud&logoColor=white\"/>
    <img src=\"${badge}/Ubuntu-26.04_LTS-E95420?style=flat&logo=ubuntu&logoColor=white\"/>
    <img src=\"${badge}/PHP-${php}-777BB4?style=flat&logo=php&logoColor=white\"/>
    <img src=\"${badge}/PostgreSQL-${pg}-4169E1?style=flat&logo=postgresql&logoColor=white\"/>
    <img src=\"${badge}/Apache-${apv}-D22128?style=flat&logo=apache&logoColor=white\"/>
    <img src=\"${badge}/Redis-${rdv}-DC382D?style=flat&logo=redis&logoColor=white\"/>
  </p>${oo_html}
  <p>
    <img src=\"https://cdn.simpleicons.org/github/8A8A8A\" width=\"14\" style=\"vertical-align: middle;\"/> <a href=\"${REPO_URL}\" target=\"_blank\">GitHub</a> &nbsp;
    <img src=\"https://cdn.simpleicons.org/discourse/8A8A8A\" width=\"14\" style=\"vertical-align: middle;\"/> <a href=\"https://help.nextcloud.com\" target=\"_blank\">Forum</a> &nbsp;
    <img src=\"https://cdn.simpleicons.org/readthedocs/8A8A8A\" width=\"14\" style=\"vertical-align: middle;\"/> <a href=\"https://docs.nextcloud.com/server/stable/admin_manual/\" target=\"_blank\">Docs</a>
  </p>
  <p style=\"font-size: 13px;\">📁 ${DATA_PATH}</p>
  <p><a href=\"${DONATE_URL}\" target=\"_blank\"><img src=\"${badge}/Buy%20me%20a%20coffee-PayPal-00457C?style=flat&logo=paypal&logoColor=white\"/></a></p>
  <p style=\"font-size: 12px; opacity: 0.7;\">powered by <a href=\"https://github.com/${GITHUB_USER}\" target=\"_blank\">${AUTHOR}</a></p>
</div>" >/dev/null
}

# ---------- main ----------------------------------------------------------------
main() {
  preflight
  collect_settings
  header
  validate
  get_template
  create_ct
  run_installer

  local ip
  ip=$(pct exec "$CTID" -- hostname -I | awk '{print $1}')
  set_notes "$ip"
  msg_ok "$(t ok_notes)"

  # ---- self-check ----
  if pct exec "$CTID" -- sudo -u www-data php /var/www/nextcloud/occ status --output=json 2>/dev/null | grep -q '"maintenance":false'; then
    msg_ok "$(t ok_occ)"
  else
    msg_warn "$(t w_occ)"
  fi
  if pct exec "$CTID" -- curl -fsS -m 5 -o /dev/null http://127.0.0.1/status.php; then
    msg_ok "$(t ok_web)"
  else
    msg_warn "$(t w_web)"
  fi
  if [[ $IMAGINARY_MODE != none ]]; then
    if pct exec "$CTID" -- curl -fsS -m 5 -o /dev/null "${IMAGINARY_URL}/health"; then
      msg_ok "$(t ok_im "$IMAGINARY_URL" "$IMAGINARY_MODE")"
    elif [[ $IMAGINARY_MODE == local ]]; then
      msg_warn "$(t w_im_local "$CTID")"
    else
      msg_warn "$(t w_im_ext "$IMAGINARY_URL")"
    fi
  fi
  if [[ $INSTALL_ONLYOFFICE == yes ]]; then
    if [[ $(pct exec "$CTID" -- curl -fsS -m 5 "http://127.0.0.1:${OO_PORT}/healthcheck" 2>/dev/null) == true ]]; then
      msg_ok "$(t ok_oo "$OO_PORT")"
      if pct exec "$CTID" -- sudo -u www-data php /var/www/nextcloud/occ onlyoffice:documentserver --check >/dev/null 2>&1; then
        msg_ok "$(t ok_oo_conn)"
      else
        msg_warn "$(t w_oo_conn)"
      fi
    else
      msg_warn "$(t w_oo_health "$CTID")"
    fi
  fi

  pad() { # pad "label" -> label padded to 18 visible chars
    local LC_ALL=C.UTF-8 l=$1
    printf '%s%*s' "$l" $(( 18 - ${#l} > 1 ? 18 - ${#l} : 1 )) ''
  }
  echo
  printf '%s%s  %s%s\n' "$GN" "$BD" "$(t f_ready)" "$CL"
  printf '  %s%s%s\n\n' "$DM" "${VERSIONS:-}" "$CL"
  printf '  %s%shttp://%s%s\n' "$(pad "$(t f_lan)")" "$BL" "$ip" "$CL"
  if [[ -n $NC_DOMAIN ]]; then
    printf '  %s%shttps://%s%s  %s\n' "$(pad "$(t f_public)")" "$BL" "$NC_DOMAIN" "$CL" "$(t f_proxy_hint "$ip")"
  fi
  printf '  %s%s\n' "$(pad "Imaginary:")" "${IMAGINARY_MODE}${IMAGINARY_URL:+ (${IMAGINARY_URL})}"
  if [[ $INSTALL_ONLYOFFICE == yes ]]; then
    if [[ -n $OO_DOMAIN ]]; then
      printf '  %s%shttps://%s%s  %s\n' "$(pad "OnlyOffice:")" "$BL" "$OO_DOMAIN" "$CL" "$(t f_oo_hint "$ip" "$OO_PORT")"
    else
      printf '  %s%shttp://%s:%s%s\n' "$(pad "OnlyOffice:")" "$BL" "$ip" "$OO_PORT" "$CL"
    fi
  fi
  printf '  %s%s%s%s\n' "$(pad "$(t f_admin_user)")" "$BD" "$NC_ADMIN_USER" "$CL"
  printf '  %s%s%s%s\n\n' "$(pad "$(t f_admin_pass)")" "$BD" "$NC_ADMIN_PASS" "$CL"
  printf '  %s %s/root/nextcloud-credentials.txt%s\n' "$(t f_creds)" "$YW" "$CL"
  printf '  %s %s/var/log/nextcloud-install.log%s\n' "$(t f_log)" "$YW" "$CL"
  printf '  occ:  pct exec %s -- sudo -u www-data php /var/www/nextcloud/occ status\n\n' "$CTID"
  printf '  %spowered by%s %s%s%s %s· %s%s\n' "$DM" "$CL" "$MG" "$AUTHOR" "$CL" "$DM" "${REPO_URL#https://}" "$CL"
  printf '  ☕ %s %s%s%s\n\n' "$(t f_donate)" "$YW" "${DONATE_URL#https://}" "$CL"
}

main "$@"
