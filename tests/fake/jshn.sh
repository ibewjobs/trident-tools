# Test stand-in for /usr/share/libubox/jshn.sh (see jq.py)
_JF="${T:-/tmp}/.jshn.$$"
json_init()     { JP=""; }
json_load()     { printf '%s' "$1" > "$_JF"; JP=""; python3 "$TESTS/fake/jq.py" "$_JF" keys "" >/dev/null 2>&1; }
json_select()   { if [ "$1" = .. ]; then JP=${JP%/*}; else python3 "$TESTS/fake/jq.py" "$_JF" has "$JP" "$1" || return 1; JP="$JP/$1"; fi; }
json_get_var()  { eval "$1=\$(python3 \"\$TESTS/fake/jq.py\" \"\$_JF\" get \"\$JP\" \"$2\")"; }
json_get_keys() { eval "$1=\$(python3 \"\$TESTS/fake/jq.py\" \"\$_JF\" keys \"\$JP\")"; }
