#!/usr/bin/env bash
# Strażnik – przywracanie z kopii.
#   sudo guarder-przywroc            → pokazuje listę kopii
#   sudo guarder-przywroc ostatnia   → przywraca najnowszą
#   sudo guarder-przywroc 2026-12-24_031200
# Przed przywróceniem robi kopię obecnego stanu. Nie zmienia config.php ani innych programów w tej samej bazie.
set -euo pipefail
umask 077
tu="$(dirname "$(readlink -f "$0")")"
# shellcheck source=deploy/wspolne.sh
. "$tu/wspolne.sh"
wczytaj
mapfile -t lista < <(find "$KOPIE" -mindepth 1 -maxdepth 1 -type d -name '20*' -printf '%f\n' | sort)
[ "${#lista[@]}" -gt 0 ] || blad "Nie ma jeszcze żadnej kopii."
if [ $# -eq 0 ]; then
  echo "Kopie (od najstarszej):"; printf '  %s\n' "${lista[@]}"
  echo; echo "Przywróć poleceniem: sudo guarder-przywroc ostatnia   (albo z datą z listy)"; exit 0
fi
ktora=$1; [ "$ktora" = ostatnia ] && ktora=${lista[-1]}
[[ "$ktora" =~ ^20[0-9_-]+$ ]] && [ -f "$KOPIE/$ktora/baza.sql.gz" ] || blad "Nie ma kopii $ktora."
gzip -t "$KOPIE/$ktora/baza.sql.gz" || blad "Ta kopia jest uszkodzona. Wybierz inną."
echo "Przywrócę stan z $ktora. Późniejsze wiadomości i zmiany ustawień znikną (obecny stan najpierw zapiszę)."
if [ "${2:-}" != --tak ]; then read -rp "Wpisz TAK, żeby kontynuować: " odp </dev/tty; [ "$odp" = TAK ] || blad "Przerwano. Nic nie zmieniono."; fi
"$tu/backup.sh"
exec 9>"$LOCK"; flock -w 600 9 || blad "Trwa inna kopia."
zcat "$KOPIE/$ktora/baza.sql.gz" | baza mariadb "$DB_NAME"
if [ -d "$KOPIE/$ktora/media" ]; then
  # Bez sudo pliki zapisuje konto panelu w kontenerze, żeby potem mogło je czytać.
  if [ "$ROOT" = 1 ]; then rsync -a "$KOPIE/$ktora/media/" "$LIB/media/"
  else tar -C "$KOPIE/$ktora/media" -cf - . | docker exec -i -u 33 "$WEB" tar --no-same-owner -C "$LIB/media" -xf -; fi
fi
# Ustawienia w panelu muszą być „nowsze” niż na iPadzie, inaczej iPad nadpisałby przywrócone dane swoimi.
baza mariadb "$DB_NAME" -e "UPDATE sz_devices SET rev = rev + 100000, config = JSON_SET(config, '\$.rev', rev) WHERE config IS NOT NULL; DELETE FROM sz_events; DELETE FROM sz_deliveries" </dev/null
echo "Gotowe. Przywrócono stan z $ktora. iPad pobierze go przy najbliższym połączeniu."
