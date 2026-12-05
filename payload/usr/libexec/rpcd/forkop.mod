#!/bin/sh
set -e
case "$1" in
	list)
		printf '%s\n' '{"status":{},"output":{},"install":{},"update":{},"remove-zapret2":{},"remove-mod":{}}'
		exit 0
		;;
	call) ;;
	*) exit 2 ;;
esac

. /usr/share/libubox/jshn.sh
job=/var/run/forkop-mod-operation
json_init
case "$2" in
	status)
		if [ -x /opt/zapret2/nfq2/nfqws2 ] &&
			grep -q ' opt/zapret2/config$' /root/forkop-zapret2-mod/installed 2>/dev/null; then
			json_add_boolean installed 1
			if [ -s /root/forkop-zapret2-mod/engine.release ]; then
				read -r version ignored < /root/forkop-zapret2-mod/engine.release
				json_add_string engine_version "$version"
			fi
		else
			json_add_boolean installed 0
		fi
		if [ -f "$job/status" ]; then
			{ IFS= read -r phase; IFS= read -r message || true; IFS= read -r operation || true; } < "$job/status"
			json_add_string phase "$phase"
			json_add_string message "$message"
			json_add_string operation "$operation"
		fi
		;;
	output)
		if [ -f "$job/status" ] && [ -f "$job/output" ]; then
			operation=$(sed -n '3p' "$job/status")
			output=$(tail -c 8192 "$job/output" | tr -d '\000-\010\013-\037\177')
			if [ "$operation" = "$(sed -n '3p' "$job/status")" ]; then
				json_add_string operation "$operation"
				json_add_string output "$output"
			fi
		fi
		;;
	install|update|remove-zapret2|remove-mod)
		result=0
		message=$(/usr/libexec/forkop-mod-manage "$2" 2>&1) || result=$?
		json_add_int code "$result"
		if [ "$result" -ne 0 ]; then
			json_add_string message "$message"
		elif [ "$2" = remove-mod ]; then
			json_add_string output "$(printf '%s' "$message" | tail -c 8192 | tr -d '\000-\010\013-\037\177')"
		fi
		;;
	*) exit 2 ;;
esac
json_dump
