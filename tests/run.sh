#!/bin/sh
# Run the trident-tools test suite. Needs dash (or another POSIX sh) and python3.
#   sh tests/run.sh            all cases
#   sh tests/run.sh survey     cases whose file name contains "survey"
TESTS=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$TESTS/.." && pwd)
ORIG_PATH=$PATH
SH=${TEST_SH:-dash}
export TESTS REPO ORIG_PATH

fail=0
echo "syntax:"
for f in "$REPO"/install.sh "$REPO"/core/*.sh "$REPO"/core/*.init "$REPO"/extras/*/*.sh "$REPO"/extras/*/*.init "$REPO"/scripts/*.sh; do
	[ -f "$f" ] || continue
	if $SH -n "$f"; then echo "  ok   $(basename "$f")"; else echo "  FAIL $(basename "$f")"; fail=1; fi
done

for c in "$TESTS"/cases/*.sh; do
	case "$(basename "$c")" in *"$1"*) ;; *) continue ;; esac
	echo "$(basename "$c" .sh):"
	$SH -c ". '$TESTS/lib.sh'; . '$c'" || fail=1
done

echo
[ $fail -eq 0 ] && echo "ALL TESTS PASSED" || echo "SOME TESTS FAILED"
exit $fail
