#!/bin/sh
set -eu
umask 077
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$base/mod-lib.sh"
. "$base/bootstrap.sh"
. "$base/engine.sh"
. "$base/scaffold.sh"
mod_release=v1.0.8
check_only=0
with_zapret=ask
component_only=0
update_only=0
for arg in "$@"; do
	case "$arg" in
		--check) check_only=1 ;;
		--with-zapret2) with_zapret=yes ;;
		--without-zapret2) with_zapret=no ;;
		--zapret2-only) component_only=1; with_zapret=yes ;;
		--update-zapret2) update_only=1 ;;
		*) die 'Usage: sh install.sh [--check] [--with-zapret2|--without-zapret2]' ;;
	esac
done
if [ -z "$mod_root" ] && [ "$check_only" -eq 0 ] && [ -z "${FORKOP_ZAPRET2_LOCK_HELD:-}" ]; then
	mkdir -p /var/run/forkop-mod-operation
	exec 9>/var/run/forkop-mod-operation/lock
	flock -n 9 || die 'Another mod operation is running.'
	export FORKOP_ZAPRET2_LOCK_HELD=1
fi
if [ "$update_only" -eq 1 ]; then
	[ "$#" -eq 1 ] || die 'Use --update-zapret2 by itself.'
	if [ -z "$mod_root" ]; then
		[ -z "$(uci changes forkop)" ] && [ -z "$(uci changes zapret2)" ] || die 'Apply pending changes first.'
	fi
	engine_update
	exit 0
fi
if [ "$component_only" -eq 1 ]; then
	[ "$with_zapret" = yes ] && [ -s "$state/installed" ] || die 'Install the Forkop mod first.'
	! grep -q ' opt/zapret2/config$' "$state/installed" || die 'Zapret2 is already enabled in the mod.'
else
	[ ! -e "$state" ] && [ ! -L "$state" ] || die "An installation or backup already exists at $state."
fi
if [ "$with_zapret" = ask ] && [ "$check_only" -eq 0 ] && [ -t 0 ]; then
	printf 'Установить компонент Zapret2? [Д/н] '
	IFS= read -r answer || exit 1
	case "$answer" in
		''|y|Y|yes|YES|д|Д|да|Да) with_zapret=yes ;;
		n|N|no|NO|н|Н|нет|Нет) with_zapret=no ;;
		*) die 'Choose --with-zapret2 or --without-zapret2.' ;;
	esac
fi
[ "$with_zapret" != ask ] || with_zapret=yes
if [ -z "$mod_root" ]; then
	[ "$(id -u)" = 0 ] || die 'Run on OpenWrt as root.'
	[ -x /etc/init.d/forkop ] || die 'Install stock Forkop 2.0.0 first.'
	[ -z "$(uci changes forkop)" ] || die 'Apply or discard pending Forkop changes first.'
	[ -z "$(uci changes zapret2)" ] || die 'Apply or discard pending Zapret2 changes first.'
	if [ "$with_zapret" = yes ] && { pidof nfqws2 >/dev/null || { [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 enabled; }; }; then
		die 'Stop Zapret2 and turn off its independent autostart before installing this mod.'
	fi
fi
config="$mod_root/opt/zapret2/config"
fresh=0
if [ "$with_zapret" = no ]; then
	:
elif [ ! -f "$config" ]; then
	fresh=1
	check_local_scaffold
elif [ -z "$mod_root" ]; then
	[ -x /etc/init.d/zapret2 ] && [ -x /opt/zapret2/nfq2/nfqws2 ] ||
		die 'Zapret2 is incomplete; restore its package before installing the mod.'
fi

cd "$base"
sha256sum -c payload.sha256 >/dev/null || die 'Payload verification failed.'
selected_path() {
	case "$1" in
		opt/zapret2/*) [ "$with_zapret" = yes ] ;;
		*) [ "$component_only" -eq 0 ] ;;
	esac
}
check_stock() {
	local pending="$1" expected mode path current key
	while read -r expected mode path; do
		selected_path "$path" || continue
		case "$path:$pending" in opt/zapret2/*:1) continue ;; esac
		current=$(fingerprint "$mod_root/$path")
		[ "$expected" = "$current" ] ||
			die "Incompatible or already modified file: /$path. Expected stock Forkop 2.0.0 / Zapret2 $zapret_version."
	done < files.manifest
	if [ "$with_zapret" = yes ] && [ "$pending" -eq 0 ]; then
		[ -f "$config" ] && [ ! -L "$config" ] || die 'Zapret2 config file is missing.'
		for key in FWTYPE POSTNAT FLOWOFFLOAD INIT_APPLY_FW DISABLE_IPV4 DISABLE_IPV6 NFQWS2_ENABLE DISABLE_CUSTOM FILTER_MARK FILTER_TTL_EXPIRED_ICMP; do
			[ "$(grep -c "^$key=" "$config")" -eq 1 ] || die "Unsupported Zapret2 config format ($key)."
		done
	fi
}
check_stock "$fresh"
if [ "$with_zapret" = yes ]; then engine_arch >/dev/null || die 'No official nfqws2 binary mapping for this architecture.'; fi
if [ "$check_only" -eq 1 ]; then
	echo 'Compatible stock files and verified payload.'
	[ "$with_zapret" = no ] || echo "Will install the official Zapret2 bol-van $engine_tag."
	exit 0
fi

was_running=0
if forkop_running; then was_running=1; fi
final_state="$state"
if [ "$component_only" -eq 0 ]; then
	state=$(mktemp -d "$final_state.preparing.XXXXXX")
	mkdir -m 700 "$state/original" "$state/component"
	cp "$mod_root/etc/config/forkop" "$state/forkop-before.uci"
	cp "$base/mod-lib.sh" "$state/mod-lib.sh"
	cp "$base/uninstall.sh" "$state/uninstall.sh"
	cp -R "$base/payload" "$base/scaffold" "$base/install.sh" "$base/bootstrap.sh" "$base/mod-lib.sh" \
		"$base/engine.sh" "$base/scaffold.sh" "$base/files.manifest" "$base/payload.sha256" "$state/component/"
	mv "$state" "$final_state"
	state="$final_state"
fi

rollback_failure() {
	local rc=$?
	trap - EXIT
	if [ "$rc" -ne 0 ]; then
		echo 'Installation failed. Restoring the previous files and packages.' >&2
		repair=--repair-install
		[ "$component_only" -eq 0 ] || repair=--repair-zapret2
		sh "$state/uninstall.sh" "$repair" || echo "Recovery data is in $state." >&2
	fi
	exit "$rc"
}
trap rollback_failure EXIT

if [ "$component_only" -eq 0 ] && command -v apk >/dev/null &&
	{ apk_cmd info -e curl >/dev/null 2>&1 || [ ! -x "$mod_root/usr/bin/curl" ]; }; then
	base_deps=forkop-zapret2-mod-base-deps
	! apk_cmd info -e "$base_deps" >/dev/null 2>&1 || die "Previous dependency transaction still exists: $base_deps."
	printf '%s\n' "$base_deps" > "$state/base-deps-owned"
	apk_cmd add --force-non-repository --virtual "$base_deps" curl unzip
fi

if [ "$fresh" -eq 1 ]; then
	prepare_local_scaffold
fi

while read -r expected mode path; do
	selected_path "$path" || continue
	case "$path:$fresh" in opt/zapret2/*:1) expected=absent ;; esac
	if [ "$expected" != absent ]; then
		mkdir -p "$state/original/$(dirname "$path")"
		cp -p "$mod_root/$path" "$state/original/$path"
	fi
	printf '%s %s %s %s\n' "$expected" "$(sha "$base/payload/$path")" "$mode" "$path"
done < files.manifest > "$state/installed.tmp"
if [ "$with_zapret" = yes ]; then
	config_source="$config"
	config_previous=absent
	config_mode=644
	if [ "$fresh" -eq 1 ]; then
		config_source="$state/scaffold.preparing/zapret2-$engine_tag/config.default"
		scaffold_rows >> "$state/installed.tmp"
	else
		cp -p "$config" "$state/original/opt/zapret2/config"
		config_previous=$(sha "$config")
		config_mode=keep-mode
	fi
	awk -F= '
		BEGIN {
			values["FWTYPE"]="nftables"; values["POSTNAT"]="1"; values["FLOWOFFLOAD"]="none"
			values["INIT_APPLY_FW"]="1"; values["DISABLE_IPV4"]="0"; values["DISABLE_IPV6"]="1"
			values["NFQWS2_ENABLE"]="1"; values["DISABLE_CUSTOM"]="1"; values["FILTER_MARK"]="\"\""
			values["FILTER_TTL_EXPIRED_ICMP"]="0"
		}
		$1 in values {print $1 "=" values[$1]; delete values[$1]; next}
		{print}
		END {for (key in values) print key "=" values[key]}
	' "$config_source" > "$state/zapret2-config.new"
	sh -n "$state/zapret2-config.new"
	printf '%s %s %s %s\n' "$config_previous" "$(sha "$state/zapret2-config.new")" "$config_mode" opt/zapret2/config >> "$state/installed.tmp"
fi
if [ "$component_only" -eq 1 ]; then
	cat "$state/installed" "$state/installed.tmp" > "$state/installed.next"
	mv "$state/installed.next" "$state/installed"
else
	cp "$state/installed.tmp" "$state/installed"
fi

while read -r previous digest mode path; do
	src="$base/payload/$path"
	if [ "$path" = opt/zapret2/config ]; then
		src="$state/zapret2-config.new"
	elif [ ! -f "$src" ]; then
		src="$state/scaffold.preparing/tree/$path"
	fi
	atomic_copy "$src" "$mod_root/$path" "$mode"
done < "$state/installed.tmp"
rm -f "$state/installed.tmp"
if [ "$fresh" -eq 1 ]; then
	FORKOP_ZAPRET2_ENGINE_ARCHIVE="$state/scaffold.preparing/upstream.tar.gz" \
		engine_apply provision "$engine_tag" "$engine_hash"
	# nfqws2 drops privileges before loading Lua and payload files.
	find "$mod_root/opt/zapret2" -type d -exec chmod 755 {} \;
	rm -rf -- "$state/scaffold.preparing"
elif [ "$with_zapret" = yes ]; then
	engine_apply install "$engine_tag" "$engine_hash"
fi
if [ "$component_only" -eq 1 ]; then
	[ "$was_running" -eq 0 ] || reload_forkop
	trap - EXIT
	echo 'Zapret2 installed.'
	exit 0
fi
[ "$was_running" -eq 0 ] || reload_forkop
restart_forkop_state
reload_luci
if [ -z "$mod_root" ]; then
	/etc/init.d/forkop-xray-groups enable
	/etc/init.d/forkop-xray-groups start
fi
printf '%s\n' "$mod_release" > "$state/release"
trap - EXIT
echo "Installed. To uninstall: sh $state/uninstall.sh"
