#!/usr/bin/env python3
"""win_iat_call_count.py -- how many calls in a PE image's .text go through one
import's IAT slot (#615: thr_self must not call TlsGetValue).

usage: win_iat_call_count.py --arch x86_64|arm64 FILE.exe NAME

Prints `imported=<0|1> calls=<n>` and exits 0; 2 on bad input. The call
decoders are win_file_err_shape.py's (x86_64 `ff 15 disp32`, arm64
adrp x16 / ldr x16 / blr x16), so both rows read the image the same way. A
PE image carries no function symbols, so the whole .text is scanned.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import win_file_err_shape as w  # noqa: E402


def main(argv):
    if len(argv) != 5 or argv[1] != "--arch" or argv[2] not in ("x86_64", "arm64"):
        sys.stderr.write(__doc__)
        return 2
    arch, path, name = argv[2], argv[3], argv[4]
    try:
        data = open(path, "rb").read()
        tva, tbytes, iat, imgbase = w.parse_pe(data)
    except (OSError, w.Fail) as e:
        sys.stderr.write("win_iat_call_count: %s\n" % e)
        return 2
    if arch == "x86_64":
        calls = w.x86_calls(tbytes, tva, iat)
    else:
        calls = w.a64_calls(tbytes, tva, iat, imgbase)
    n = sum(1 for c in calls if c[1] == name)
    print("imported=%d calls=%d" % (1 if name in iat.values() else 0, n))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
