# shellcheck shell=bash
# Wspólne funkcje skryptów Strażnika. Ustawienia: /etc/guarder/guarder.env (tworzy je install.sh).
# GUARDER_KORZEN: tylko do testów (inny folder zamiast /).
ETC=${GUARDER_KORZEN:-}/etc/guarder
export LIB=${GUARDER_KORZEN:-}/var/lib/guarder
export LOCK=/run/guarder.lock

blad() { echo "BŁĄD: $*" >&2; exit 1; }
# Odczyt KLUCZ=WARTOŚĆ dosłownie – plik nigdy nie jest wykonywany.
wartosc() { [ -f "$1" ] || return 0; sed -n "s/^$2=//p" "$1" | head -n1; }
[ "$(id -u)" = 0 ] || blad "Uruchom przez sudo."

wczytaj() {
  [ -f "$ETC/guarder.env" ] && [ -f "$ETC/live.env" ] || blad "Najpierw uruchom deploy/install.sh."
  TRYB=$(wartosc "$ETC/guarder.env" TRYB)
  PANEL=$(wartosc "$ETC/guarder.env" PANEL)
  WEB=$(wartosc "$ETC/guarder.env" WEB)
  DB=$(wartosc "$ETC/guarder.env" DB)
  KOPIE=$(wartosc "$ETC/guarder.env" KOPIE)
  BASE_URL=$(wartosc "$ETC/live.env" BASE_URL)
  DB_NAME=$(wartosc "$ETC/live.env" DB_NAME)
  export TRYB PANEL WEB DB KOPIE BASE_URL DB_NAME
  # Skrypty kasują stare kopie jako root – folder musi być tym, którego się spodziewamy.
  [[ "$KOPIE" == /*/guarder ]] || blad "Nieprawidłowy folder kopii w $ETC/guarder.env."
  [ -n "$DB_NAME" ] && [ -d "$PANEL" ] || blad "Niepełne ustawienia w $ETC."
}
# Program bazy (mariadb, mariadb-dump) z danymi z live.env; hasło przez zmienną, żeby nie było go widać na liście procesów.
baza() {
  local prog=$1 u p; shift
  u=$(wartosc "$ETC/live.env" DB_USER); p=$(wartosc "$ETC/live.env" DB_PASS)
  if [ "$TRYB" = docker ]; then MYSQL_PWD="$p" docker exec -i -e MYSQL_PWD "$DB" "$prog" -u"$u" "$@"
  else MYSQL_PWD="$p" "$prog" -u"$u" -h"$(wartosc "$ETC/live.env" DB_HOST)" -P"$(wartosc "$ETC/live.env" DB_PORT)" "$@"; fi
}
