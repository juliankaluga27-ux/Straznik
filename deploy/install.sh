#!/usr/bin/env bash
# Strażnik – instalacja na VPS (Ubuntu 24.04+, Debian 12+). Uruchom:  sudo bash deploy/install.sh
# Bez sudo (bash deploy/install.sh) działa tylko na serwerze z Dockerem, gdy to konto może go używać i pisać w folderze panelu:
# wszystko trafia do ~/guarder, a kopie i pilnowanie uruchamia crontab. Pomija wtedy fail2ban, zaporę i instalację programów.
# Można uruchamiać wielokrotnie: dokłada tylko to, czego brakuje, i aktualizuje usługę „na żywo”.
# Sam rozpoznaje serwer:
#   docker – panel działa już w kontenerze za Caddy (jak na multiplicatingkid.pl): dokłada jeden kontener, nic nie zastępuje,
#   system – czysty serwer: nginx + HTTPS, PHP, MariaDB i usługa systemd.
# Przed zmianą istniejącego pliku pyta i robi jego kopię w /var/backups/guarder/pliki.
#   --tak                       odpowiada „tak” na pytania (zaporę, która mogłaby coś odciąć, zostawia bez zmian)
#   --adres=https://domena/guarder/
#   --ntfy=ntfy.domena.pl       własny serwer ntfy zamiast ntfy.sh (tylko serwer z Dockerem; domena musi już wskazywać na ten serwer)
set -euo pipefail
umask 022
tu="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
repo="$(dirname "$tu")"
# shellcheck source=deploy/wspolne.sh
. "$tu/wspolne.sh"

TAK=0; ADRES=""; NTFY=""
for a in "$@"; do case "$a" in --tak) TAK=1 ;; --adres=*) ADRES=${a#*=} ;; --ntfy=*) NTFY=${a#*=} ;; *) blad "Nieznana opcja: $a" ;; esac; done
KOPIE=${GUARDER_KORZEN:-}/var/backups/guarder
CEL=${GUARDER_KORZEN:-}/opt/guarder
ZNAK="Strażnik: plik instalatora"

krok() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
info() { echo "   $*"; }
pytanie() { # treść, domyślnie t|n
  local o
  [ "$TAK" = 1 ] && return 0
  read -rp "   $1 [$([ "$2" = t ] && echo T/n || echo t/N)] " o </dev/tty || blad "Brak terminala. Użyj --tak."
  o=${o:-$2}; [[ "$o" =~ ^[tTyY] ]]
}
kopia_pliku() { local d; d="$KOPIE/pliki/$(date +%F_%H%M%S)"; mkdir -p "$d"; chmod 700 "$KOPIE" "$KOPIE/pliki"; cp -p "$1" "$d/$(echo "${1#/}" | tr / _)"; info "Kopia: $d"; }
# Zapisuje plik ze standardowego wejścia. Cudzego pliku nie rusza bez pytania.
zapisz() { # ścieżka, prawa
  local t; t=$(mktemp); cat > "$t"
  if [ -f "$1" ]; then
    if cmp -s "$t" "$1"; then unlink "$t"; return 0; fi
    if ! grep -q "$ZNAK" "$1"; then
      pytanie "Plik $1 już istnieje i jest inny. Zastąpić go?" n || { info "Zostaje stary: $1"; unlink "$t"; return 1; }
    fi
    kopia_pliku "$1"
  fi
  mkdir -p "$(dirname "$1")"; install -m "$2" "$t" "$1"; unlink "$t"; info "Zapisano $1"
}

# ---------------------------------------------------------------- rozpoznanie serwera
krok "Sprawdzam serwer"
# shellcheck disable=SC1091
. /etc/os-release
case "${ID:-}" in ubuntu) [ "${VERSION_ID%%.*}" -ge 22 ] ;; debian) [ "${VERSION_ID%%.*}" -ge 12 ] ;; *) false ;; esac || blad "Obsługuję Ubuntu 22.04+ i Debiana 12+."
TRYB=system; WEB=""; DB=""; PANEL=""; FPM=""; CADDY=""; PLIK_CADDY=""
if command -v docker >/dev/null; then
  while read -r c; do
    while read -r src; do
      [ -n "$src" ] && [ -f "$src/guarder/api.php" ] && { WEB=$c; PANEL="$src/guarder"; TRYB=docker; }
    done < <(docker inspect "$c" -f '{{range .Mounts}}{{println .Source}}{{end}}')
  done < <(docker ps --format '{{.Names}}')
fi
if [ "$TRYB" = docker ]; then
  etykieta() { docker inspect "$1" -f "{{index .Config.Labels \"com.docker.compose.$2\"}}"; }
  PROJEKT=$(etykieta "$WEB" project); FOLDER=$(etykieta "$WEB" project.working_dir); USL_WEB=$(etykieta "$WEB" service)
  [ -n "$PROJEKT" ] && [ -d "$FOLDER" ] || blad "Kontener $WEB nie jest z docker compose – nie umiem bezpiecznie dołożyć usługi."
  while read -r c; do case "$(docker inspect "$c" -f '{{.Config.Image}}')" in mariadb*|mysql*) DB=$c; USL_DB=$(etykieta "$c" service) ;; esac; done < <(docker ps --filter "label=com.docker.compose.project=$PROJEKT" --format '{{.Names}}')
  [ -n "$DB" ] || blad "Nie znalazłem kontenera bazy w projekcie $PROJEKT."
  while read -r c; do case "$(docker inspect "$c" -f '{{.Config.Image}}')" in caddy*) CADDY=$c ;; esac; done < <(docker ps --filter publish=443 --format '{{.Names}}')
  [ -n "$CADDY" ] || blad "Nie znalazłem Caddy na porcie 443."
  while read -r m; do
    f=$(grep -rlE "^[[:space:]]*reverse_proxy[[:space:]]+$WEB(:80)?[[:space:]]*\$" "$m" 2>/dev/null | head -n1 || true); [ -n "$f" ] && PLIK_CADDY=$f
  done < <(docker inspect "$CADDY" -f '{{range .Mounts}}{{if eq .Type "bind"}}{{println .Source}}{{end}}{{end}}' | sed '/^$/d')
  [ -n "$PLIK_CADDY" ] || blad "Nie znalazłem w ustawieniach Caddy wpisu dla $WEB."
  SIEC=""
  for s in $(docker inspect "$WEB" -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}'); do docker inspect "$CADDY" -f '{{range $k, $v := .NetworkSettings.Networks}}{{println $k}}{{end}}' | grep -cx "$s" >/dev/null && SIEC=$s; done
  [ -n "$SIEC" ] || blad "Caddy i $WEB nie mają wspólnej sieci."
  info "Panel działa w Dockerze: $WEB (pliki: $PANEL), baza: $DB, HTTPS: $CADDY."
  info "Dołożę tylko kontener guarder-live. Inne strony i programy na tym serwerze zostają bez zmian."
else
  [ "$ROOT" = 1 ] || blad "Na serwerze bez Dockera uruchom przez sudo."
  info "Czysty serwer: zainstaluję nginx, PHP, MariaDB i usługę na żywo."
  zajete=$(ss -tlnpH '( sport = :80 or sport = :443 )' 2>/dev/null | grep -v nginx || true)
  [ -z "$zajete" ] || blad "Porty 80/443 zajmuje inny program. Nie ruszam go: $zajete"
fi
if [ -z "$ADRES" ]; then
  ADRES=$(wartosc "$ETC/live.env" BASE_URL); [ -n "$ADRES" ] || ADRES=https://multiplicatingkid.pl/guarder/
  if [ "$TAK" = 0 ]; then read -rp "   Adres panelu [$ADRES]: " o </dev/tty; ADRES=${o:-$ADRES}; fi
fi
ADRES="${ADRES%/}/"
[[ "$ADRES" =~ ^https?://([a-z0-9.-]+)(:[0-9]+)?(/[A-Za-z0-9_-]+)*/$ ]] || blad "Adres ma wyglądać tak: https://twoja-domena.pl/guarder/"
DOMENA=${BASH_REMATCH[1]}
SCIEZKA="/${ADRES#*://*/}"; [ "$SCIEZKA" = "/" ] || SCIEZKA="${SCIEZKA%/}"; [ "$SCIEZKA" = / ] && blad "Panel musi być w podfolderze, np. /guarder/."
[ -n "$NTFY" ] || NTFY=$(wartosc "$ETC/guarder.env" NTFY)
if [ -n "$NTFY" ]; then
  [ "$TRYB" = docker ] || blad "Własny ntfy instaluję tylko na serwerze z Dockerem. Bez tej opcji użyty będzie darmowy ntfy.sh."
  [[ "$NTFY" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || blad "Podaj samą domenę, np. --ntfy=ntfy.twoja-domena.pl"
fi
if [ "$ROOT" = 0 ]; then
  info "Tryb bez administratora: pliki w $GUARDER_KORZEN, bez zmian w systemie."
  for f in "$FOLDER" "$PLIK_CADDY" "$(dirname "$PLIK_CADDY")"; do [ -w "$f" ] || blad "To konto nie może zmieniać $f – uruchom przez sudo."; done
  for p in curl rsync gzip flock crontab; do command -v "$p" >/dev/null || blad "Brakuje programu $p – uruchom przez sudo."; done
fi
pytanie "Zaczynamy?" t || blad "Przerwano. Nic nie zmieniono."

# ---------------------------------------------------------------- pakiety, foldery
if [ "$ROOT" = 1 ]; then
krok "Programy"
export DEBIAN_FRONTEND=noninteractive
pakiety=(curl rsync gzip util-linux fail2ban unattended-upgrades)
if [ "$TRYB" = system ]; then
  pakiety+=(nginx php-fpm php-mysql php-mbstring php-curl php-xml mariadb-server nodejs npm ffmpeg certbot python3-certbot-nginx ufw openssl)
fi
brak=(); for p in "${pakiety[@]}"; do dpkg -s "$p" 2>/dev/null | grep -c '^Status: install ok installed' >/dev/null || brak+=("$p"); done
if [ "${#brak[@]}" -gt 0 ]; then info "Instaluję: ${brak[*]}"; apt-get update -qq; apt-get install -y -qq "${brak[@]}" >/dev/null; else info "Wszystko już jest."; fi
if [ "$TRYB" = system ] && [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 18 ]; then blad "Ten system ma za stary Node.js (potrzebny 18+). Użyj Ubuntu 24.04 albo Debiana 12."; fi
if [ ! -f /etc/apt/apt.conf.d/20auto-upgrades ]; then
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n// %s\n' "$ZNAK" | zapisz /etc/apt/apt.conf.d/20auto-upgrades 644
fi

install -d -m 750 -o 33 -g 33 "$LIB" "$LIB/media" "$LIB/log"
install -d -m 750 -o 0 -g 33 "$ETC"
else
  install -d -m 700 "$GUARDER_KORZEN" "$ETC" "$RUN"; mkdir -p "$LIB/media"
  # Panel (konto 33 w kontenerze) zapisuje, a to konto czyta do kopii zapasowej. Dotyczy tylko nowego folderu Strażnika.
  docker run --rm --network none -u 0 -v "$LIB:/d" --entrypoint sh "$(docker inspect "$WEB" -f '{{.Config.Image}}')" -c "chown 33:$(id -g) /d /d/media && chmod 2770 /d /d/media"
fi
install -d -m 700 "$KOPIE" "$KOPIE/pliki"
[ "$ROOT" = 0 ] || [ -f "$LIB/log/logowania.log" ] || install -m 640 -o 33 -g 33 /dev/null "$LIB/log/logowania.log"

# ---------------------------------------------------------------- panel na czystym serwerze
if [ "$TRYB" = system ]; then
  krok "Panel i baza"
  PANEL="/var/www/html$SCIEZKA"
  FPM=$(basename "$(find /lib/systemd/system -name 'php*-fpm.service' | sort -V | tail -n1)" .service)
  mkdir -p "$PANEL"
  if [ ! -f "$PANEL/api.php" ]; then cp "$repo"/server/* "$repo/server/.htaccess" "$PANEL/"; info "Skopiowano panel do $PANEL"; fi
  if [ ! -f "$PANEL/config.php" ]; then
    systemctl enable --now mariadb >/dev/null 2>&1 || true
    haslo=$(openssl rand -hex 24)
    mariadb -e "CREATE DATABASE IF NOT EXISTS guarder CHARACTER SET utf8mb4; CREATE USER IF NOT EXISTS 'guarder'@'127.0.0.1' IDENTIFIED BY '$haslo'; ALTER USER 'guarder'@'127.0.0.1' IDENTIFIED BY '$haslo'; GRANT ALL ON guarder.* TO 'guarder'@'127.0.0.1';"
    (umask 077; printf "<?php\nreturn [\n    'db_host' => '127.0.0.1',\n    'db_name' => 'guarder',\n    'db_user' => 'guarder',\n    'db_pass' => '%s',\n    // Po założeniu konta zmień na false.\n    'allow_registration' => true,\n    'auto_update' => true,\n];\n" "$haslo" > "$PANEL/config.php")
    info "Utworzono bazę i config.php"
  fi
  chown -R 33:33 "$PANEL"; chmod 640 "$PANEL/config.php"
fi

# ---------------------------------------------------------------- config.php i live.env
krok "Ustawienia (config.php)"
php_run() { if [ "$TRYB" = docker ]; then docker exec -i -u 0 "$WEB" php -- "$@"; else php -- "$@"; fi < "$tu/konfiguruj.php"; }
if [ "$TRYB" = docker ]; then
  CFG=$(docker inspect "$WEB" -f '{{range .Mounts}}{{println .Source .Destination}}{{end}}' | awk -v s="$(dirname "$PANEL")" '$1==s{print $2}')/guarder/config.php; LIVE_URL=http://guarder-live:8091
else CFG="$PANEL/config.php"; LIVE_URL=http://127.0.0.1:8091; fi
ust=("base_url=$ADRES" "live_url=$LIVE_URL" "media_dir=$LIB/media")
[ "$ROOT" = 1 ] && ust+=("auth_log=$LIB/log/logowania.log") # czyta go fail2ban
[ -n "$NTFY" ] && ust+=("ntfy_server=https://$NTFY")
[ -f "$PANEL/config.php" ] || blad "Brak $PANEL/config.php."
zmiany=$(php_run "$CFG" --sprawdz=1 "${ust[@]}"); info "$zmiany"
if [[ "$zmiany" == Dopisz* ]]; then
  pytanie "Dopisać to na końcu config.php (reszta bez zmian)?" t || blad "Bez tych ustawień usługa nie zadziała. Przerwano."
  kopia_pliku "$PANEL/config.php"
fi
t=$(mktemp); chmod 600 "$t"; php_run "$CFG" "${ust[@]}" > "$t"
if [ "$ROOT" = 1 ]; then install -m 640 -o 0 -g 33 "$t" "$ETC/live.env"
else install -m 644 "$t" "$ETC/live.env"; fi # czyta go konto 33 w kontenerze; folder nadrzędny ma prawa 700
unlink "$t"
printf 'TRYB=%s\nPANEL=%s\nWEB=%s\nDB=%s\nFPM=%s\nKOPIE=%s\nNTFY=%s\n' "$TRYB" "$PANEL" "$WEB" "$DB" "$FPM" "$KOPIE" "$NTFY" > "$ETC/guarder.env"; chmod 640 "$ETC/guarder.env"
info "Zapisano $ETC/live.env (tylko dla serwera)."

# ---------------------------------------------------------------- usługa „na żywo”
krok "Usługa na żywo"
mkdir -p "$CEL/live" "$CEL/deploy"
install -m 644 "$repo"/live/*.js "$repo"/live/package*.json "$repo/live/Dockerfile" "$repo/live/.dockerignore" "$CEL/live/"
install -m 755 "$tu"/*.sh "$CEL/deploy/"
if [ "$TRYB" = docker ]; then
  usl_ntfy=""
  if [ -n "$NTFY" ]; then
    [ "$ROOT" = 1 ] || blad "Własny ntfy wymaga uruchomienia przez sudo."
    install -d -m 750 -o 33 -g 33 "$LIB/ntfy"
    usl_ntfy="  guarder-ntfy:
    image: binwiederhier/ntfy
    container_name: guarder-ntfy
    command: serve
    restart: unless-stopped
    user: \"33:33\"
    mem_limit: 128m
    environment: { NTFY_BASE_URL: \"https://$NTFY\", NTFY_UPSTREAM_BASE_URL: \"https://ntfy.sh\", NTFY_BEHIND_PROXY: \"true\", NTFY_CACHE_FILE: /ntfy/cache.db, NTFY_LISTEN_HTTP: \":8080\" }
    volumes: [\"$LIB/ntfy:/ntfy\"]
    networks: [guarder_proxy]
"
  fi
  zapisz "$FOLDER/docker-compose.override.yml" 644 <<Y || blad "Dołóż ręcznie zawartość z INSTRUKCJA.txt do swojego docker-compose.override.yml i uruchom instalator ponownie."
# $ZNAK (dokłada usługę Strażnika do docker-compose.yml; nie edytuj – zmiany robi deploy/install.sh)
services:
  $USL_WEB:
    volumes:
      - $LIB:$LIB
  guarder-live:
    build: $CEL/live
    image: guarder-live
    container_name: guarder-live
    restart: unless-stopped
    user: "33:33"
    read_only: true
    tmpfs: [/tmp]
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    mem_limit: 384m
    depends_on: [$USL_DB]
    environment:
      LIVE_ENV_FILE: $ETC/live.env
      HOST: 0.0.0.0
      NOTIFY_HOST: 0.0.0.0
    volumes:
      - $LIB:$LIB
      - $ETC/live.env:$ETC/live.env:ro
    networks: [default, guarder_proxy]
${usl_ntfy}networks:
  guarder_proxy:
    external: true
    name: $SIEC
Y
  info "Buduję i uruchamiam (strona może nie odpowiadać przez kilka sekund)…"
  (cd "$FOLDER" && docker compose build -q guarder-live && docker compose up -d "$USL_WEB" guarder-live ${NTFY:+guarder-ntfy} && docker compose restart guarder-live) >/dev/null
  if ! grep -q 'guarder-live:8090' "$PLIK_CADDY"; then
    if pytanie "Dopisać do $PLIK_CADDY przekierowanie $SCIEZKA/live/ do usługi?" t; then
      kopia_pliku "$PLIK_CADDY"; stary=$(mktemp); cp "$PLIK_CADDY" "$stary"; nowy=$(mktemp)
      awk -v w="$WEB" -v p="$SCIEZKA" '!z && $1=="reverse_proxy" && ($2==w || $2==w":80") && NF==2 { print "\t# Strażnik: usługa na żywo"; print "\thandle " p "/live/* {"; print "\t\treverse_proxy guarder-live:8090"; print "\t}"; z=1 } { print }' "$stary" > "$nowy"
      cat "$nowy" > "$PLIK_CADDY"
      if docker exec "$CADDY" caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1; then docker exec "$CADDY" caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1; info "Caddy: gotowe."
      else cat "$stary" > "$PLIK_CADDY"; blad "Caddy nie przyjął zmiany – przywróciłem poprzedni plik."; fi
      unlink "$stary"; unlink "$nowy"
    else info "Bez tego działa tylko odpytywanie co kilka sekund."; fi
  fi
  if [ -n "$NTFY" ]; then
    plik_ntfy="$(dirname "$PLIK_CADDY")/guarder-ntfy.caddy"
    printf '# %s\n%s {\n\treverse_proxy guarder-ntfy:8080\n}\n' "$ZNAK" "$NTFY" | zapisz "$plik_ntfy" 644 || true
    if docker exec "$CADDY" caddy adapt --config /etc/caddy/Caddyfile 2>/dev/null | grep -c "$NTFY" >/dev/null; then docker exec "$CADDY" caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1; info "Własny ntfy: https://$NTFY"
    else unlink "$plik_ntfy"; info "UWAGA: Caddy nie czyta plików z tego folderu – dopisz stronę $NTFY ręcznie."; fi
  fi
else
  (cd "$CEL/live" && npm ci --omit=dev --no-audit --no-fund --silent)
  zapisz /etc/systemd/system/guarder-live.service 644 <<U || true
# $ZNAK
[Unit]
Description=Strażnik – usługa na żywo
After=network.target mariadb.service
StartLimitIntervalSec=0
[Service]
User=www-data
Group=www-data
WorkingDirectory=$CEL/live
Environment=LIVE_ENV_FILE=$ETC/live.env
ExecStart=/usr/bin/node server.js
Restart=always
RestartSec=3
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=$LIB
[Install]
WantedBy=multi-user.target
U
  # Po certbocie plik ma dopisane HTTPS – wtedy go nie ruszamy.
  if ! grep -qs 'managed by Certbot' /etc/nginx/sites-available/guarder; then
  zapisz /etc/nginx/sites-available/guarder 644 <<N || true
# $ZNAK (linie z dopiskiem Certbot dodaje certbot)
server {
    listen 80;
    listen [::]:80;
    server_name $DOMENA;
    root /var/www/html;
    index index.html index.php;
    client_max_body_size 8m;
    location ~ /\. { deny all; }
    location ^~ $SCIEZKA/backups/ { deny all; }
    location ~ ^$SCIEZKA/(config|config\.example|lib|lib_live)\.php\$ { deny all; }
    location ^~ $SCIEZKA/live/ {
        proxy_pass http://127.0.0.1:8090;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_buffering off;
        proxy_read_timeout 120s;
    }
    location = $SCIEZKA/manifest.webmanifest { default_type application/manifest+json; }
    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/$FPM.sock;
        fastcgi_read_timeout 60s;
    }
    location / { try_files \$uri \$uri/ =404; }
}
N
  fi
  ln -sfn /etc/nginx/sites-available/guarder /etc/nginx/sites-enabled/guarder
  nginx -t >/dev/null 2>&1 || blad "nginx zgłasza błąd w ustawieniach: sprawdź poleceniem nginx -t"
  systemctl daemon-reload; systemctl enable --now "$FPM" nginx >/dev/null 2>&1; systemctl reload nginx
  systemctl enable guarder-live >/dev/null 2>&1; systemctl restart guarder-live
  if [[ "$ADRES" == https://* ]]; then
    info "Certyfikat HTTPS dla $DOMENA…"
    certbot --nginx -d "$DOMENA" --non-interactive --agree-tos --register-unsafely-without-email --redirect --keep-until-expiring >/dev/null 2>&1 \
      || info "UWAGA: nie udało się pobrać certyfikatu. Sprawdź, czy domena $DOMENA wskazuje na ten serwer, i uruchom instalator ponownie."
  fi
fi

# ---------------------------------------------------------------- kopie i strażnik serwera
krok "Codzienne kopie i strażnik serwera"
if [ "$ROOT" = 0 ]; then
  t=$(mktemp); stary=$(mktemp); crontab -l > "$stary" 2>/dev/null || true
  { grep -vF "# $ZNAK" "$stary" || true
    echo "40 2 * * * $CEL/deploy/backup.sh >> $GUARDER_KORZEN/kopie.log 2>&1 # $ZNAK"
    echo "*/5 * * * * $CEL/deploy/watchdog.sh >/dev/null 2>&1 # $ZNAK"; } > "$t"
  if ! cmp -s "$t" "$stary"; then
    install -m 600 "$stary" "$KOPIE/pliki/crontab_$(date +%F_%H%M%S)"; crontab "$t"; info "Dopisano dwa zadania do crontab (reszta bez zmian)."
  fi
  unlink "$t"; unlink "$stary"
else
zegar() { # nazwa, opis, polecenie, kiedy
  zapisz "/etc/systemd/system/$1.service" 644 <<U || true
# $ZNAK
[Unit]
Description=$2
[Service]
Type=oneshot
ExecStart=$3
U
  zapisz "/etc/systemd/system/$1.timer" 644 <<U || true
# $ZNAK
[Unit]
Description=$2
[Timer]
$4
[Install]
WantedBy=timers.target
U
}
zegar guarder-kopia "Strażnik – kopia bazy i plików" "$CEL/deploy/backup.sh" $'OnCalendar=*-*-* 02:40:00\nPersistent=true'
zegar guarder-straznik "Strażnik – pilnowanie serwera" "$CEL/deploy/watchdog.sh" $'OnBootSec=5min\nOnUnitActiveSec=5min'
ln -sfn "$CEL/deploy/restore.sh" /usr/local/sbin/guarder-przywroc
ln -sfn "$CEL/deploy/backup.sh" /usr/local/sbin/guarder-kopia
systemctl daemon-reload
systemctl enable --now guarder-kopia.timer guarder-straznik.timer >/dev/null 2>&1

# ---------------------------------------------------------------- fail2ban i zapora
krok "Ochrona logowania (fail2ban)"
lancuch=INPUT; [ "$TRYB" = docker ] && lancuch=DOCKER-USER # ruch do kontenerów omija INPUT
zapisz /etc/fail2ban/filter.d/guarder.conf 644 <<F || true
# $ZNAK
[Definition]
failregex = straznik: nieudane logowanie \S+ ip=<HOST>\s*$
F
{
  echo "# $ZNAK"
  # Blokadę SSH dokładamy tylko, gdy nikt jej jeszcze nie ustawił.
  grep -rqsE '^\[sshd\]' /etc/fail2ban/jail.local /etc/fail2ban/jail.d --include='*.local' || printf '[sshd]\nenabled = true\n\n'
  printf '[guarder]\nenabled = true\nfilter = guarder\nlogpath = %s\nbackend = polling\nmaxretry = 10\nfindtime = 15m\nbantime = 1h\nignoreip = 127.0.0.0/8 ::1 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16\naction = iptables-multiport[name=guarder, port="80,443", protocol=tcp, chain=%s]\n' "$LIB/log/logowania.log" "$lancuch"
} | zapisz /etc/fail2ban/jail.d/guarder.conf 644 || true
zapisz /etc/logrotate.d/guarder 644 <<F || true
# $ZNAK
$LIB/log/*.log {
    su www-data www-data
    weekly
    rotate 8
    compress
    missingok
    notifempty
    create 640 www-data www-data
}
F
systemctl enable fail2ban >/dev/null 2>&1; systemctl restart fail2ban || info "UWAGA: fail2ban się nie uruchomił (sprawdź: systemctl status fail2ban)."

krok "Zapora (ufw)"
ssh_porty=$({ sshd -T 2>/dev/null || true; } | awk '$1=="port"{print $2}' | sort -u | xargs); ssh_porty=${ssh_porty:-22}
if ! command -v ufw >/dev/null; then info "Brak ufw – pomijam."
elif ufw status | grep -c '^Status: active' >/dev/null; then
  for p in $ssh_porty 80 443; do ufw allow "$p/tcp" >/dev/null; done
  info "Zapora już działa. Dopilnowałem portów: $ssh_porty, 80, 443. Innych reguł nie zmieniam."
else
  inne=$(ss -tulnH | awk '{print $1" "$5}' | grep -vE '127\.0\.0\.|\[::1\]|%lo' | sed -E 's/ .*:([0-9]+)$/ \1/' | sort -u | awk '{print $2"/"$1}' | grep -vxE "(${ssh_porty// /|}|80|443)/tcp|443/udp" | tr '\n' ' ' || true)
  info "Zapora jest wyłączona. Włączę ją i zostawię otwarte: SSH ($ssh_porty), 80, 443."
  [ -n "$inne" ] && info "UWAGA: programy na portach: $inne przestaną być dostępne z internetu."
  # Zawsze pytamy osobno (także przy --tak), jeśli coś mogłoby przestać działać.
  if [ -z "$inne" ] && pytanie "Włączyć zaporę?" t || { [ -n "$inne" ] && TAK=0 && [ -t 0 ] && pytanie "Na pewno włączyć zaporę?" n; }; then
    for p in $ssh_porty 80 443; do ufw allow "$p/tcp" >/dev/null; done
    ufw --force enable >/dev/null; info "Zapora włączona."
  else info "Zapora bez zmian."; fi
fi

# ---------------------------------------------------------------- sprawdzenie
fi
krok "Sprawdzam, czy działa"
port=443; [[ "$ADRES" == http://* ]] && port=80
sprawdz() { curl -fsS -m 10 --resolve "$DOMENA:$port:127.0.0.1" "$@" 2>/dev/null | grep -c '"ok":true' >/dev/null; }
wynik=0
for _ in 1 2 3 4 5 6 7 8 9 10; do sprawdz "${ADRES}live/health" && break; sleep 2; done
if sprawdz -H 'Content-Type: application/json' -H 'X-Requested-With: Straznik' -d '{"action":"me"}' "${ADRES}api.php"; then info "✓ panel"; else info "✗ panel nie odpowiada"; wynik=1; fi
if sprawdz "${ADRES}live/health"; then info "✓ usługa na żywo"; else info "✗ usługa na żywo nie odpowiada"; wynik=1; fi
if [ ! -f "$PANEL/lib_live.php" ]; then info "✗ panel jest w starej wersji – zaktualizuj go do 1.18.0 (Konto → Aktualizacje panelu)"; wynik=1
elif "$CEL/deploy/backup.sh"; then info "✓ kopia zapasowa"; else info "✗ kopia się nie udała"; wynik=1; fi
if [ "$wynik" = 0 ]; then echo; echo "Gotowe! Teraz w panelu otwórz zakładkę Powiadomienia."; else echo; echo "Nie wszystko działa – skopiuj ten tekst i wyślij do sprawdzenia (nie ma w nim haseł)."; fi
exit "$wynik"
