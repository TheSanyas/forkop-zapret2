#!/bin/sh

zapret_version=0.9.20260307-r1
deps_group=forkop-zapret2-mod-deps

apk_cmd() {
	if [ -n "$mod_root" ]; then
		apk --root "$mod_root" --no-network --repositories-file /dev/null "$@"
	else
		apk "$@"
	fi
}
