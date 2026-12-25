#!/usr/bin/env bash
# Strażnik – kopia bazy (tylko tabele Strażnika), zdjęć, nagrań i config.php. Uruchamia się sama co noc; kopie trzymane 14 dni.
set -euo pipefail
umask 077
# shellcheck source=deploy/wspolne.sh
. "$(dirname "$(readlink -f "$0")")/wspolne.sh"
wczytaj
exec 9>"$LOCK"; flock -w 600 9 || blad "Trwa inna kopia albo przywracanie."

# Nazwa ma sekundy – gdy dwie kopie wypadną w tej samej, druga chwilę czeka.
dzien=$(date +%F_%H%M%S)
while [ -e "$KOPIE/$dzien" ]; do sleep 1; dzien=$(date +%F_%H%M%S); done
cel="$KOPIE/$dzien"
# Niedokończone kopie mają w nazwie „robocza” i nigdy nie są brane do przywracania.
rob=$(mktemp -d "$KOPIE/robocza.XXXXXX")

# W tej samej bazie mogą być inne programy – bierzemy tylko tabele sz_*.
mapfile -t tabele < <(baza mariadb -N "$DB_NAME" -e "SHOW TABLES LIKE 'sz\\_%'" </dev/null)
[ "${#tabele[@]}" -gt 5 ] || blad "Nie widzę tabel Strażnika w bazie."
baza mariadb-dump --single-transaction --skip-lock-tables --no-tablespaces --default-character-set=utf8mb4 "$DB_NAME" "${tabele[@]}" </dev/null | gzip -9 > "$rob/baza.sql.gz"
gzip -t "$rob/baza.sql.gz"
zcat "$rob/baza.sql.gz" | tail -n 1 | grep -c 'Dump completed' >/dev/null || blad "Kopia bazy jest niepełna."
cp -p "$PANEL/config.php" "$rob/config.php"

# Zdjęcia i nagrania: niezmienione pliki są wspólne z poprzednią kopią (dowiązania), więc 14 kopii zajmuje mało miejsca.
poprz=$(find "$KOPIE" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort | tail -n 1)
opcje=(-a)
[ -n "$poprz" ] && [ -d "$poprz/media" ] && opcje+=("--link-dest=$poprz/media")
rsync "${opcje[@]}" "$LIB/media/" "$rob/media/"

touch "$rob"   # rsync przenosi datę folderu – kopia ma mieć dzisiejszą
mv "$rob" "$cel"
# Tylko foldery kopii (nazwa z datą albo niedokończone) starsze niż 14 dni.
find "${KOPIE:?}" -mindepth 1 -maxdepth 1 -type d \( -name '20??-??-??_*' -o -name 'robocza.*' \) -mtime +14 -exec rm -r -- {} +
echo "Kopia gotowa: $cel ($(du -sh "$cel" | cut -f1))"
