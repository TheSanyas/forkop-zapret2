#!/bin/sh
set -eu
umask 077

version=v1.0.11
archive=forkop-2.0.0-zapret2-mod.tar.gz
archive_sha256=ff17560a4a475f679b5699528f8d0c368f8e0c1676e8c0901874958ecf1297df
release_url=https://github.com/TheSanyas/forkop-zapret2/releases/download/$version

fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

case "$#:${1:-}" in
	0:) [ -t 0 ] || fail 'Откройте интерактивный SSH или укажите --with-zapret2 либо --without-zapret2.' ;;
	1:--check|1:--with-zapret2|1:--without-zapret2) ;;
	*) fail 'Допустим один флаг из списка: --check, --with-zapret2, --without-zapret2.' ;;
esac

[ "$(id -u)" = 0 ] || fail 'Запустите установщик от имени root.'
[ -x /etc/init.d/forkop ] || fail 'Сначала установите штатный Forkop 2.0.0.'
command -v apk >/dev/null 2>&1 || fail 'Нужен OpenWrt с пакетным менеджером apk.'

work=$(mktemp -d /tmp/forkop-install.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"

printf 'Скачиваем мод Forkop %s…\n' "$version"
if command -v curl >/dev/null 2>&1; then
	curl -qfsSL --connect-timeout 15 --max-time 120 -o "$archive" "$release_url/$archive" || fail 'Не удалось скачать архив с GitHub.'
else
	wget -T 30 -O "$archive" "$release_url/$archive" || fail 'Не удалось скачать архив с GitHub.'
fi
printf '%s  %s\n' "$archive_sha256" "$archive" | sha256sum -c - || fail 'Контрольная сумма архива не совпала.'
tar -xzf "$archive"
sh ./forkop-2.0.0-zapret2-mod/install.sh "$@"
