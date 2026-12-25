#!/usr/bin/env bash
# Strażnik serwera: co 5 minut sprawdza panel i usługę „na żywo”. Gdy coś nie odpowiada – restart, a gdy to nie pomoże – alarm (ntfy/Telegram).
set -uo pipefail
# shellcheck source=deploy/wspolne.sh
. "$(dirname "$(readlink -f "$0")")/wspolne.sh"
wczytaj
mkdir -p "$RUN/guarder-watchdog" && cd "$RUN/guarder-watchdog" || exit 1   # pliki panel.alarm i live.alarm = „alarm już wysłany”
host=$(printf '%s' "$BASE_URL" | sed -E 's#^https?://([^/:]+).*#\1#'); port=443
[[ "$BASE_URL" == http://* ]] && port=80
# Pytamy ten serwer bezpośrednio (127.0.0.1), żeby awaria DNS nie wyglądała jak awaria panelu.
pytaj() { curl -fsS -m 10 --resolve "$host:$port:127.0.0.1" "$@" 2>/dev/null; }
dziala() {
  case "$1" in
    panel) pytaj -H 'Content-Type: application/json' -H 'X-Requested-With: Straznik' -d '{"action":"me"}' "${BASE_URL}api.php" | grep -c '"ok":true' >/dev/null ;;
    live) pytaj "${BASE_URL}live/health" | grep -c '"ok":true' >/dev/null ;;
  esac
}
alarm() {
  local tresc=$1 n u c; n=$(wartosc "$LIB/alarm.txt" ntfy); u=$(wartosc "$LIB/alarm.txt" tg_url); c=$(wartosc "$LIB/alarm.txt" tg_chat)
  logger -t guarder "$tresc"
  [ -n "$n" ] && curl -fsS -m 15 -H 'Title: Straznik - serwer' -H 'Priority: high' -d "$tresc" "$n" >/dev/null 2>&1
  # Adres z tokenem przez standardowe wejście, żeby nie było go widać na liście procesów.
  [ -n "$u" ] && printf 'url = "%s"\n' "$u" | curl -fsS -m 15 -K - --data-urlencode "chat_id=$c" --data-urlencode "text=$tresc" >/dev/null 2>&1
  return 0
}
uruchom_ponownie() {
  case "$TRYB-$1" in
    docker-live) docker restart -t 5 guarder-live ;;
    docker-panel) docker restart "$WEB" ;;
    *-live) systemctl restart guarder-live ;;
    *-panel) systemctl restart "$(wartosc "$ETC/guarder.env" FPM)" nginx ;;
  esac >/dev/null 2>&1
}
sprawdz() { # panel|live, opis
  if dziala "$1"; then
    if [ -f "$1.alarm" ]; then unlink "$1.alarm"; alarm "✅ $2 znowu działa."; fi
    return
  fi
  sleep "${PRZERWA:-15}"; dziala "$1" && return   # chwilowa czkawka
  [ -n "$(find . -name "$1.alarm" -mmin -60)" ] && return   # alarm już był; kolejny restart najwyżej co godzinę
  logger -t guarder "$1 nie odpowiada – restart"
  uruchom_ponownie "$1"; sleep "${PRZERWA:-25}"
  if dziala "$1"; then logger -t guarder "$1 działa po restarcie"; return; fi
  [ -f "$1.alarm" ] || alarm "🚨 $2 nie działa i restart nie pomógł. Sprawdź serwer."
  touch "$1.alarm"
}
sprawdz panel "Panel Strażnika"
sprawdz live "Usługa na żywo Strażnika"
exit 0
