# shellcheck shell=bash
# Wspólne funkcje skryptów Strażnika. Ustawienia: /etc/guarder/guarder.env (tworzy je install.sh).
# Bez sudo wszystko leży w folderze domowym (~/guarder), a zamiast systemd działa crontab użytkownika.
# GUARDER_KORZEN: inny folder zamiast / (testy).
ROOT=1; [ "$(id -u)" = 0 ] || { ROOT=0; GUARDER_KORZEN=${GUARDER_KORZEN:-$HOME/guarder}; }
export ROOT
ETC=${GUARDER_KORZEN:-}/etc/guarder
export LIB=${GUARDER_KORZEN:-}/var/lib/guarder
export RUN=${GUARDER_KORZEN:-}/run
export LOCK=$RUN/guarder.lock

blad() { echo "BŁĄD: $*" >&2; exit 1; }
# Odczyt KLUCZ=WARTOŚĆ dosłownie – plik nigdy nie jest wykonywany.
wartosc() { [ -f "$1" ] || return 0; sed -n "s/^$2=//p" "$1" | head -n1; }

wczytaj() {
  [ -f "$ETC/guarder.env" ] && [ -f "$ETC/live.env" ] || blad "Najpierw uruchom deploy/install.sh."
  TRYB=$(wartosc "$ETC/guarder.env" TRYB)
  PANEL=$(wartosc "$ETC/guarder.env" PANEL)
  WEB=$(wartosc "$ETC/guarder.env" WEB)
  DB=$(wartosc "$ETC/guarder.env" DB)
  KOPIE=$(wartosc "$ETC/guarder.env" KOPIE)
  BASE_URL=$(wartosc "$ETC/live.env" BASE_URL)
  DB_NAME=$(wartosc "$ETC/live.env" DB_NAME)
  [ "$ROOT" = 1 ] || [ "$TRYB" = docker ] || blad "Uruchom przez sudo."
  export TRYB PANEL WEB DB KOPIE BASE_URL DB_NAME
  # Skrypty kasują stare kopie – folder musi być tym, którego się spodziewamy.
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
