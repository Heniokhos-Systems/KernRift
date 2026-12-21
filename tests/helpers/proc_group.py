"""Run a program so that nothing it started outlives it (#532).

run_group(argv, timeout, **popen_kw) is subprocess.run(argv, timeout=timeout, **popen_kw) with the program in a
process group of its own (a new session). When the program ends, normally or by the limit, the whole group gets
SIGKILL: a child the program left behind (a Windows program's `cmd /c start /b ...` under Wine, say) dies with it.
On Windows, which has no process groups, only the program itself is killed.
On a timeout the Wine prefix is also stopped (stop_wine), and subprocess.TimeoutExpired is raised as before.

stop_wine(program) stops the wineserver of $WINEPREFIX (tests/helpers/wine/wineserver -k, then -w) when program
is the Wine helper tests/helpers/wine/wine and WINEPREFIX is set; otherwise it does nothing. -k also ends what a
Windows program left running in the prefix outside the group. A runner calls it once, at its end
(atexit.register(proc_group.stop_wine, runner[0]), which also runs on sys.exit and on an uncaught exception): after
every start it would make each start begin with a cold wineserver.

Import: sys.path.insert(0, <tests/helpers>); import proc_group."""
import os, signal, subprocess

HERE = os.path.dirname(os.path.realpath(__file__))
WINE = os.path.join(HERE, "wine", "wine")
SERVER = os.path.join(HERE, "wine", "wineserver")


def stop_wine(program):
    if not os.environ.get("WINEPREFIX") or not program or os.path.realpath(program) != os.path.realpath(WINE):
        return
    for a in ("-k", "-w"):
        try:
            subprocess.run([SERVER, a], stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=70)
        except (OSError, subprocess.TimeoutExpired):
            pass


def _killpg(p):
    try:
        if hasattr(os, "killpg"):
            os.killpg(p.pid, signal.SIGKILL)
        elif p.poll() is None:   # Windows: no process groups here; the program itself
            p.kill()
    except (ProcessLookupError, PermissionError):
        pass


def run_group(argv, timeout, input=None, capture_output=False, **popen_kw):
    if capture_output:
        popen_kw["stdout"] = popen_kw["stderr"] = subprocess.PIPE
    if input is not None:
        popen_kw["stdin"] = subprocess.PIPE
    with subprocess.Popen(argv, start_new_session=hasattr(os, "killpg"), **popen_kw) as p:
        try:
            out, err = p.communicate(input, timeout=timeout)
        except subprocess.TimeoutExpired as e:
            _killpg(p)
            p.communicate()
            stop_wine(popen_kw.get("executable") or argv[0])
            raise subprocess.TimeoutExpired(p.args, timeout, output=e.output, stderr=e.stderr) from None
        except BaseException:
            _killpg(p)
            p.wait()
            raise
        _killpg(p)   # what the program left behind in its group
        return subprocess.CompletedProcess(p.args, p.returncode, out, err)
