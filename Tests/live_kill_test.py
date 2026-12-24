#!/usr/bin/python3
"""Live test of `port kill`. Only touches servers it starts itself, in temp folders, on unused ports."""
import json, os, pty, re, select, shutil, signal, socket, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

PORT = os.path.abspath(sys.argv[1])
TMP = os.path.realpath(tempfile.mkdtemp(prefix="portcaptain-live-"))
started, failures = [], []
C = r'''
#include <arpa/inet.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
/* server <port> <4|6> <plain|stubborn|fork> */
int main(int c, char **v) {
  int six = v[2][0] == '6', one = 1, fd = socket(six ? AF_INET6 : AF_INET, SOCK_STREAM, 0);
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
  if (!strcmp(v[3], "stubborn")) signal(SIGTERM, SIG_IGN);
  struct sockaddr_in a = {0}; struct sockaddr_in6 b = {0};
  a.sin_family = AF_INET; a.sin_port = htons(atoi(v[1])); a.sin_addr.s_addr = inet_addr("127.0.0.1");
  b.sin6_family = AF_INET6; b.sin6_port = a.sin_port; b.sin6_addr = in6addr_loopback;
  if (six) setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, sizeof one);
  if (bind(fd, six ? (void *)&b : (void *)&a, six ? sizeof b : sizeof a) || listen(fd, 8)) return 1;
  if (!strcmp(v[3], "fork")) if (!fork()) { while (getppid() != 1) usleep(50000); return 0; }
  for (;;) { int k = accept(fd, 0, 0); if (k >= 0) { write(k, "ok", 2); close(k); } }
}'''
NODE = 'require("http").createServer((q,r)=>r.end("ok")).listen(+process.argv[2],process.argv[3]||"127.0.0.1")\n'

def check(name, ok, info=""):
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else f"\n      {info!r}"), flush=True)
    if not ok: failures.append(name)

def folder(path, files):
    d = os.path.join(TMP, path)
    for f, text in files.items():
        os.makedirs(os.path.dirname(os.path.join(d, f)), exist_ok=True)
        open(os.path.join(d, f), "w").write(text)
    os.makedirs(d, exist_ok=True)
    return d

def start(args, cwd, port, env=None, family=socket.AF_INET, host="127.0.0.1"):
    p = subprocess.Popen(args, cwd=cwd, env={**os.environ, **(env or {})}, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    started.append(p)
    for _ in range(100):
        if answers(port, family, host): return p
        time.sleep(0.05)
    raise RuntimeError(f"{args} did not start")

def answers(port, family=socket.AF_INET, host="127.0.0.1"):
    s = socket.socket(family); s.settimeout(1)
    try: s.connect((host, port)); return True
    except OSError: return False
    finally: s.close()

def look(port): return json.loads(subprocess.run([PORT, str(port), "--json"], capture_output=True, text=True).stdout)["listeners"]

def kill(port, *replies):
    """Runs `port kill` in a real pseudo terminal and answers each prompt."""
    pid, fd = pty.fork()
    if pid == 0: os.execv(PORT, [PORT, "kill", str(port)])
    out, replies, end, seen = "", list(replies), time.time() + 40, 0
    while time.time() < end:
        if not select.select([fd], [], [], 0.2)[0]: continue
        try: data = os.read(fd, 4096)
        except OSError: break
        if not data: break
        out += data.decode(errors="replace")
        if re.search(r"(\[y/N\]|to confirm:|to cancel:) $", out[seen:]):
            seen = len(out); os.write(fd, ((replies.pop(0) if replies else "n") + "\n").encode())
    else: os.kill(pid, signal.SIGKILL)
    return os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) if hasattr(os, "waitstatus_to_exitcode") else os.WEXITSTATUS(os.waitpid(pid, 0)[1]), out

def two_projects(p):
    f = {"package.json": '{"name":"shop"}', "s.js": NODE}
    a = folder("one/shop", {**f, ".git/HEAD": "ref: refs/heads/main\n"}); b = folder("two/shop", {**f, ".git/HEAD": "ref: refs/heads/feature\n"})
    pa, pb = start(["node", "s.js", str(p)], a, p), start(["node", "s.js", str(p + 1)], b, p + 1)
    la, lb = look(p)[0], look(p + 1)[0]
    check("same project twice: folder and branch differ", (la["project"], la["folder"], la["branch"], lb["folder"], lb["branch"]) == ("shop", a, "main", b, "feature"), (la, lb))
    r = subprocess.run([PORT, "kill", str(p)], capture_output=True, text=True, stdin=subprocess.DEVNULL)
    check("refuses without a terminal, server untouched", r.returncode == 5 and answers(p), r)
    code, out = kill(p, "n"); check("answer n cancels, server untouched", code == 6 and answers(p), out)
    code, out = kill(p, "y")
    check("kills the first server, port is free", code == 0 and "is free" in out and pa.wait(2) is not None and not answers(p), out)
    check("the other project still runs", pb.poll() is None and answers(p + 1) and look(p + 1)[0]["pid"] == pb.pid)

def stubborn(p):
    s = start([SERVER, str(p), "4", "stubborn"], folder("stubborn", {"package.json": "{}"}), p)
    code, out = kill(p, "y", "n"); check("ignores SIGTERM: reported as still running", code == 7 and s.poll() is None, out)
    code, out = kill(p, "y", "y"); check("Force Kill works", code == 0 and s.wait(2) == -9, out)

def restarter(p):
    d = folder("loop", {"package.json": '{"name":"loop"}', "s.js": NODE, "run.sh": "while true; do node s.js %d; done\n" % p})
    w = start(["/bin/bash", "run.sh"], d, p)
    code, out = kill(p, "y", "n"); check("restart is reported with its watcher", code == 8 and "taken again" in out and f"PID {w.pid}" in out and answers(p), out)
    code, out = kill(p, "y", "y"); check("stopping the watcher too frees the port", code == 0 and w.wait(2) is not None and not answers(p), out)

def idle_watcher(p):
    d = folder("watch", {"package.json": '{"name":"watch"}', "s.js": NODE})
    w = start(["node", "--watch", "s.js", str(p)], d, p)
    code, out = kill(p, "y", "y"); check("idle watcher is named and stopped", code == 0 and "may start the server again" in out and w.wait(2) is not None, out)

def path_watcher(p):
    d = folder("path", {"package.json": '{"name":"path"}', "src/s.js": NODE})
    w = start(["node", "--watch-path=./src", "./src/s.js", str(p)], d, p)
    code, out = kill(p, "y", "y"); check("node --watch-path is named and stopped", code == 0 and f"node --watch-path (PID {w.pid})" in out and w.wait(2) is not None, out)

def nodemon(p):
    d = folder("nm", {"package.json": '{"name":"nm"}', "s.js": NODE,
        "node_modules/.bin/nodemon": 'require("child_process").spawn(process.execPath,["s.js",process.argv[2]]);setInterval(()=>{},1e3)'})
    w = start(["node", d + "/node_modules/.bin/nodemon", str(p)], d, p)
    code, out = kill(p, "y", "y"); check("nodemon is named, with its full command", code == 0 and f"nodemon (PID {w.pid})" in out and f"{d}/node_modules/.bin/nodemon {p}" in out and w.wait(2) is not None, out)

def families(p):
    d = folder("dual", {"package.json": '{"name":"dual"}', "s.js": NODE})
    a = start([SERVER, str(p), "4", "plain"], d, p); b = start([SERVER, str(p), "6", "plain"], d, p, family=socket.AF_INET6, host="::1")
    r = look(p); check("IPv4 and IPv6 owned by two processes: both shown with warning", len(r) == 2 and all(x["portConflict"] for x in r), r)
    code, out = kill(p, str(a.pid), "y"); check("kills only the chosen one, names the other", code == 8 and "still used by" in out and b.poll() is None and a.wait(2) is not None, out)
    start(["node", "s.js", str(p + 1), "::"], d, p + 1)
    r = look(p + 1); check("network badge for ::", len(r) == 1 and r[0]["reachableFromNetwork"], r)

def forked(p):
    start([SERVER, str(p), "4", "fork"], folder("fork", {"package.json": "{}"}), p)
    r = look(p); check("forked worker is merged without a false warning", len(r) == 1 and len(r[0]["workerPids"]) == 1 and not r[0]["portConflict"], r)
    code, out = kill(p, "y"); check("server with worker is stopped", code == 0 and not answers(p), out)

def origins(p):
    d = folder("gone", {"s.js": NODE}); dead = subprocess.Popen(["/usr/bin/true"]); dead.wait()
    clean = {k: v for k, v in os.environ.items() if not re.match("CLAUDE|TERM_PROGRAM|__CFB", k)}
    def orphan(port, env):  # the shell exits at once, so launchd becomes the parent
        subprocess.run(["/bin/sh", "-c", 'node s.js "$0" >/dev/null 2>&1 & echo $! > pid$0', str(port)], cwd=d, env={**clean, **env})
        pid = int(open(f"{d}/pid{port}").read()); orphans.append(pid)
        for _ in range(100):
            if answers(port): return
            time.sleep(0.05)
    orphan(p, {"CLAUDECODE": "1", "CLAUDE_PID": str(dead.pid)}); orphan(p + 1, {})
    a, b = look(p)[0], look(p + 1)[0]
    check("Claude origin survives a closed session", (a["startedBy"], a["sessionClosed"]) == ("Claude", True), a)
    check("no evidence means Unknown", b["startedBy"] == "Unknown", b)
    shutil.rmtree(d); a = look(p)[0]
    check("deleted folder: row still shown with note", "deleted" in (a.get("note") or ""), a)

def guarded(p):
    d = folder("guard", {"package.json": "{}"})
    for name, port in (("claude", p), ("redis-server", p + 1)): shutil.copy(SERVER, f"{d}/{name}"); start([f"{d}/{name}", str(port), "4", "plain"], d, port)
    code, out = kill(p, "y", "y"); check("a Claude session is refused", code == 5 and answers(p), out)
    code, out = kill(p + 1, "y", "y"); check("database needs a second, typed confirmation", code == 6 and answers(p + 1), out)
    code, out = kill(p + 1, "y", "redis"); check("database stops after typing its name", code == 0 and not answers(p + 1), out)

orphans = []
try:
    src = os.path.join(TMP, "server.c"); SERVER = os.path.join(TMP, "server"); open(src, "w").write(C)
    subprocess.run(["cc", "-w", src, "-o", SERVER], check=True)
    ports, n = [], 47100
    tests = [two_projects, stubborn, restarter, idle_watcher, path_watcher, nodemon, families, forked, origins, guarded]
    while len(ports) < len(tests):
        if all(not answers(n + i) and not answers(n + i, socket.AF_INET6, "::1") for i in (0, 1)): ports.append(n)
        n += 10
    def run(t, p):
        try: t(p)
        except Exception as e: check(f"{t.__name__} ran", False, e)
    with ThreadPoolExecutor(10) as ex: list(ex.map(run, tests, ports))
finally:
    for p in started:
        if p.poll() is None:
            try: os.killpg(p.pid, signal.SIGKILL)
            except OSError: pass
            p.wait()
    for pid in orphans:
        try: os.kill(pid, signal.SIGKILL)
        except OSError: pass
    shutil.rmtree(TMP, ignore_errors=True)
print(f"{len(failures)} failed" if failures else "All live tests passed")
sys.exit(bool(failures))
