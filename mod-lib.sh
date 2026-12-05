#!/bin/sh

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
