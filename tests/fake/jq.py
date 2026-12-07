#!/usr/bin/env python3
# Minimal stand-in for OpenWrt's jshn, used only by the test suite.
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(1)
op, path = sys.argv[2], [p for p in sys.argv[3].split('/') if p]
def get(d, k):
    return d[int(k) - 1] if isinstance(d, list) else d[k]
try:
    for p in path:
        d = get(d, p)
    if op == 'keys':
        print(' '.join(str(i + 1) for i in range(len(d))) if isinstance(d, list) else ' '.join(d))
    elif op == 'has':
        sys.exit(0 if isinstance(get(d, sys.argv[4]), (dict, list)) else 1)
    else:
        x = get(d, sys.argv[4])
        if isinstance(x, (dict, list)):
            print('')
        elif isinstance(x, bool):
            print(1 if x else 0)
        else:
            print(x)
except Exception:
    sys.exit(1)
