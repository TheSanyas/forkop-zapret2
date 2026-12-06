#!/bin/sh
set -eu
umask 077
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

mod_root=${FORKOP_ZAPRET2_TEST_ROOT:-}
if [ -n "$mod_root" ]; then
	case "$mod_root" in
		/tmp/forkop-zapret2-fixture.*) [ -d "$mod_root/etc/config" ] ;;
		*) echo 'Недопустимый путь к тестовой системе.' >&2; exit 2 ;;
	esac
fi
state="$mod_root/root/forkop-zapret2-mod"

die() { echo "$*" >&2; exit 1; }
sha() { sha256sum "$1" | cut -d ' ' -f 1; }

fingerprint() {
	if [ -f "$1" ] && [ ! -L "$1" ]; then
		sha "$1"
	elif [ -e "$1" ] || [ -L "$1" ]; then
		echo special
	else
		echo absent
	fi
}

atomic_copy() {
	local src="$1" path="$2" mode="$3" temp
	mkdir -p "$(dirname "$path")"
	temp=$(mktemp "$path.fz.XXXXXX")
	if ! {
		case "$mode" in
			preserve) cp -p "$src" "$temp" ;;
			keep-mode) cp -p "$path" "$temp" && cat "$src" > "$temp" ;;
			*) cp "$src" "$temp" && chmod "$mode" "$temp" ;;
		esac && mv -f "$temp" "$path"
	}; then
		rm -f "$temp"
		return 1
	fi
}

forkop_running() {
	if [ -n "$mod_root" ]; then
		[ -f "$mod_root/forkop-running" ]
	else
		pidof sing-box >/dev/null && nft list table inet ForkopTable >/dev/null 2>&1
	fi
}

reload_forkop() {
	[ -n "$mod_root" ] || /etc/init.d/forkop reload
}

restart_forkop_state() {
	if [ -z "$mod_root" ] && /etc/init.d/forkop-state status >/dev/null 2>&1; then
		/etc/init.d/forkop-state restart
	fi
}

reload_luci() {
	[ -n "$mod_root" ] || /etc/init.d/rpcd reload
}

zapret_version=0.9.20260307-r1
deps_group=forkop-zapret2-mod-deps

apk_cmd() {
	if [ -n "$mod_root" ]; then
		apk --root "$mod_root" --no-network --repositories-file /dev/null "$@"
	else
		apk "$@"
	fi
}

managed_zapret_version() {
	if [ -f "$state/active-zapret2.version" ]; then
		read -r version digest < "$state/active-zapret2.version"
		[ "$(fingerprint "$state/active-zapret2.apk")" = "$digest" ] ||
			die 'Контрольная сумма APK из резервной копии не совпала.'
		printf '%s\n' "$version"
	else
		printf '%s\n' "$zapret_version"
	fi
}

remove_bootstrapped_package() {
	local owned=0 retained
	if [ -f "$state/bootstrap-owned" ]; then owned=1; fi
	[ "$owned" -eq 1 ] || [ "${1:-}" = remove-component ] || return 0
	if apk_cmd info -e zapret2 >/dev/null 2>&1; then
		version=$(managed_zapret_version) || exit 1
		apk_cmd list --installed zapret2 | awk '{print $1}' | grep -Fxq "zapret2-$version" ||
			die 'Пакет Zapret2 был заменён после установки мода. Удаление остановлено.'
		apk_cmd --no-scripts del zapret2
		if apk_cmd info -e zapret2 >/dev/null 2>&1; then
			die 'Zapret2 нужен другому пакету. Группа зависимостей сохранена.'
		fi
	fi
	if [ "$owned" -eq 1 ] && apk_cmd info -e "$deps_group" >/dev/null 2>&1; then
		apk_cmd del "$deps_group"
	fi
	# APK owns the shipped files only. Preserve configs and host lists generated later.
	retained=$(mktemp -d "$state/zapret2-retained.XXXXXX")
	if [ -e "$mod_root/etc/config/zapret2" ] || [ -L "$mod_root/etc/config/zapret2" ]; then
		mv "$mod_root/etc/config/zapret2" "$retained/zapret2.uci"
	fi
	if [ -e "$mod_root/opt/zapret2" ] || [ -L "$mod_root/opt/zapret2" ]; then
		mv "$mod_root/opt/zapret2" "$retained/zapret2"
	fi
	for file in active-zapret2.apk active-zapret2.version active-zapret2.release.sha; do
		if [ -f "$state/$file" ]; then mv "$state/$file" "$retained/$file"; fi
	done
	rm -f "$state/bootstrap-owned"
}
component_only=0
case "${1:-}" in
	'') repair=0 ;;
	--repair-install) repair=1 ;;
	--zapret2-only) repair=0; component_only=1 ;;
	--repair-zapret2) repair=1; component_only=1 ;;
	*) die 'Команда удаления: sh uninstall.sh' ;;
esac

missing_installation_record() {
	if [ -n "$mod_root" ] || [ ! -f /usr/libexec/forkop-zapret2-control ]; then
		echo 'Мод Forkop не установлен.'
		return 0
	fi
	die 'Не найдена резервная копия этой установки. Для ранней сборки используйте её собственный сценарий отката.'
}

if [ -z "$mod_root" ]; then
	[ "$(id -u)" = 0 ] || die 'Запустите команду от имени root на роутере с OpenWrt.'
	if [ -z "${FORKOP_ZAPRET2_LOCK_HELD:-}" ]; then
		mkdir -p /var/run/forkop-mod-operation
		exec 9>/var/run/forkop-mod-operation/lock
		flock -n 9 || die 'Мод уже выполняет другую операцию. Дождитесь её завершения.'
	fi
	[ -z "$(uci changes forkop)" ] || die 'Сначала примените или отмените изменения в Forkop.'
	if [ -f /etc/config/zapret2 ]; then
		[ -z "$(uci changes zapret2)" ] || die 'Сначала примените или отмените изменения в Zapret2.'
	fi
fi

forkop_uci() {
	if [ -n "$mod_root" ]; then
		mkdir -p "$mod_root/tmp/uci" "$mod_root/tmp/uci-overrides"
		uci -c "$mod_root/etc/config" -C "$mod_root/tmp/uci-overrides" -P "$mod_root/tmp/uci" "$@"
	else
		uci "$@"
	fi
}
remove_base_deps() {
	if [ -f "$state/base-deps-owned" ] && apk_cmd info -e forkop-zapret2-mod-base-deps >/dev/null 2>&1; then
		apk_cmd del forkop-zapret2-mod-base-deps
	fi
}
remove_local_scaffold() {
	[ -f "$state/scaffold-owned" ] || return 0
	if apk_cmd info -e "$deps_group" >/dev/null 2>&1; then apk_cmd del "$deps_group"; fi
	if [ -d "$mod_root/opt/zapret2" ]; then
		retained=$(mktemp -d "$state/zapret2-retained.XXXXXX")
		mv "$mod_root/opt/zapret2" "$retained/zapret2"
	fi
	rm -f "$state/scaffold-owned"
}
if [ ! -s "$state/installed" ]; then
	if [ -f "$state/bootstrap-owned" ] || [ -f "$state/scaffold-owned" ] || [ -f "$state/base-deps-owned" ] || [ "$repair" -eq 1 ]; then
		remove_bootstrapped_package
		remove_local_scaffold
		remove_base_deps
		mv "$state" "$state.removed.$(date +%Y%m%d-%H%M%S).$$"
		echo 'Файлы незавершённой установки Zapret2 удалены.'
		exit 0
	fi
	missing_installation_record
	exit 0
fi

selected_path() {
	[ "$component_only" -eq 0 ] && return 0
	case "$1" in opt/zapret2/*|etc/init.d/zapret2) return 0 ;; *) return 1 ;; esac
}

if [ "$component_only" -eq 1 ] && [ "$repair" -eq 0 ]; then
	grep -q ' opt/zapret2/config$' "$state/installed" || die 'Zapret2 не установлен через этот мод.'
	if [ ! -f "$state/scaffold-owned" ]; then
		version=$(managed_zapret_version) || exit 1
		command -v apk >/dev/null && apk_cmd list --installed zapret2 | awk '{print $1}' | grep -Fxq "zapret2-$version" ||
			die 'Установленная версия пакета Zapret2 не поддерживается.'
	fi
fi
if [ "$repair" -eq 0 ] && { [ "$component_only" -eq 1 ] || [ -f "$state/bootstrap-owned" ]; } &&
	apk_cmd info -e zapret2 >/dev/null 2>&1; then
	version=$(managed_zapret_version) || exit 1
	apk_cmd list --installed zapret2 | awk '{print $1}' | grep -Fxq "zapret2-$version" ||
		die 'Пакет Zapret2 изменился после установки.'
	dependents=$(apk_cmd info --rdepends zapret2 | sed '1d; /^[[:space:]]*$/d')
	[ -z "$dependents" ] || die 'Zapret2 нужен другому установленному пакету.'
	apk_cmd --simulate --no-scripts del zapret2 >/dev/null
fi

# Preflight the full restore before changing files or disabling sections.
conflicts=0
while read -r original patched mode path; do
	selected_path "$path" || continue
	target="$mod_root/$path"
	current=$(fingerprint "$target")
	if [ "$current" != "$original" ] && [ "$current" != "$patched" ]; then
		echo "Файл изменился после установки: /$path" >&2
		conflicts=$((conflicts + 1))
	fi
	if [ "$original" != absent ]; then
		[ "$(fingerprint "$state/original/$path")" = "$original" ] ||
			die "Резервная копия файла /$path отсутствует или повреждена."
	fi
done < "$state/installed"
[ "$conflicts" -eq 0 ] || die "Удаление остановлено. Сохраните $state и проверьте перечисленные файлы."

if [ "$component_only" -eq 0 ] && [ -z "$mod_root" ] && grep -q ' etc/init.d/forkop-xray-groups$' "$state/installed" &&
	[ -x /etc/init.d/forkop-xray-groups ]; then
	if /etc/init.d/forkop-xray-groups status >/dev/null 2>&1; then
		/etc/init.d/forkop-xray-groups stop
	fi
	/etc/init.d/forkop-xray-groups disable
fi

was_running=0
if forkop_running; then was_running=1; fi
if [ "$repair" -eq 0 ]; then
	config_snapshot=$(mktemp "$state/forkop-before-uninstall.XXXXXX")
	cp -p "$mod_root/etc/config/forkop" "$config_snapshot"
	sections=$(forkop_uci -q show forkop | sed -n "s/^\(forkop\.[^.]*\)\.action='zapret2'$/\1/p")
	if [ -n "$sections" ]; then
		if ! {
			for section in $sections; do
				[ "$(forkop_uci -q get "$section")" = section ] || continue
				printf 'set %s.action=connection\nset %s.enabled=0\n' "$section" "$section"
			done
		} | forkop_uci batch || ! forkop_uci commit forkop; then
			forkop_uci revert forkop
			die 'Не удалось перевести секции Zapret2 в режим Connection.'
		fi
		if [ "$was_running" -eq 1 ] && ! reload_forkop; then
			atomic_copy "$config_snapshot" "$mod_root/etc/config/forkop" preserve
			reload_forkop || true
			die 'Forkop не смог применить изменения секций.'
		fi
	fi
fi

if [ -z "$mod_root" ] && grep -q ' opt/zapret2/config$' "$state/installed" && pidof nfqws2 >/dev/null; then
	/etc/init.d/zapret2 stop
	! pidof nfqws2 >/dev/null || die 'Не удалось остановить службу Zapret2.'
fi

while read -r original patched mode path; do
	selected_path "$path" || continue
	target="$mod_root/$path"
	if [ "$(fingerprint "$target")" = "$patched" ]; then
		if [ "$original" = absent ]; then
			rm -f "$target"
		else
			atomic_copy "$state/original/$path" "$target" preserve
		fi
	fi
done < "$state/installed"
if [ "$component_only" -eq 1 ]; then
	if [ -f "$state/scaffold-owned" ]; then
		remove_local_scaffold
	elif [ "$repair" -eq 0 ]; then
		remove_bootstrapped_package remove-component
	else
		remove_bootstrapped_package
	fi
	awk '$4 !~ /^opt\/zapret2\// && $4 != "etc/init.d/zapret2"' "$state/installed" > "$state/installed.next"
	mv "$state/installed.next" "$state/installed"
	rm -f "$state/engine.release"
	echo 'Zapret2 удалён. Мод Forkop остаётся установленным.'
	exit 0
fi
plan="$mod_root/var/run/forkop-zapret2-profiles"
if [ -d "$plan" ]; then
	rm -f "$plan"/manifest "$plan"/*.args
	rmdir "$plan"
fi
rmdir "$mod_root/www/luci-static/resources/view/forkop-zapret2" 2>/dev/null || true
remove_bootstrapped_package
remove_local_scaffold
remove_base_deps
[ "$was_running" -eq 0 ] || reload_forkop
if grep -q ' usr/lib/forkop/service/state_service\.uc$' "$state/installed"; then
	restart_forkop_state
fi
archive="$state.removed.$(date +%Y%m%d-%H%M%S).$$"
mv "$state" "$archive"
if [ "${FORKOP_ZAPRET2_DEFER_RPC_RELOAD:-}" = 1 ]; then
	(sleep 2; reload_luci) 9>&- </dev/null >/dev/null 2>&1 &
else
	reload_luci
fi
echo "Мод удалён. Копии исходных файлов и настроек сохранены в $archive"
