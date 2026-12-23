# cb_parse.py CHECK_BACKUP_PY xml|table FILE -- run apk/check_backup.py's chunk decoders (pool, xml, table) on FILE
# without its module body, which runs the APK backup suite (the file has no __main__ guard): the source from
# `def pool` up to `BACKUP =` is executed with a `need` that raises. Prints "parsed", or "refused: <what>" with
# status 1. Used by parser_py_helpers_bounded_on_malformed (#548) to show a malformed chunk is refused, not looped on.
import struct, sys
src = open(sys.argv[1]).read()
body = src[src.index("def pool(b, o):"):src.index("BACKUP = ")]
class Refused(Exception):
    pass
def need(ok, what):
    if not ok:
        raise Refused(what)
g = {"struct": struct, "need": need, "NONE": 0xFFFFFFFF, "NS": "http://schemas.android.com/apk/res/android"}
exec(body, g)
try:
    g[sys.argv[2]](open(sys.argv[3], "rb").read())
except Refused as e:
    print("refused: %s" % e)
    sys.exit(1)
print("parsed")
