#!/usr/bin/env python3
"""
RoChess! x Stockfish 19 - yerel koypru (bridge)

Roblox (executor) Lua scripti bu sunucuya localhost uzerinden FEN gonderir,
sunucu Stockfish'i UCI ile calistirir ve en iyi hamleyi JSON olarak doner.

Kurulum (repo kokunden):
    python bridge\\stockfish_bridge.py
    # Stockfish exe bulunamazsa:
    #   powershell -ExecutionPolicy Bypass -File .\\bridge\\download_stockfish.ps1
    # Patricia exe bulunamazsa ("Aggressive" modu icin):
    #   powershell -ExecutionPolicy Bypass -File .\\bridge\\download_patricia.ps1

Kullanim:
    POST http://127.0.0.1:8765/bestmove     {"fen": "...", "movetime": 500, "engine": "stockfish"}
    # engine: "stockfish" (Best modu) | "patricia" (Aggressive modu)
    GET  http://127.0.0.1:8765/bestmove?fen=...&movetime=500
    GET  http://127.0.0.1:8765/health

Sadece 127.0.0.1 dinler; disariya acilmaz.
"""

import argparse
import json
import os
import queue
import shutil
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

DEFAULT_PORT = 8765
DEFAULT_MOVETIME_MS = 500

# Aday exe konumlari (bu dosyanin klasoru ve bir ust klasor = repo koku)
ENGINE_CANDIDATES = {
    "stockfish": [
        "stockfish-windows-x86-64-universal.exe",
        os.path.join("stockfish", "stockfish-windows-x86-64-universal.exe"),
        os.path.join("stockfish-windows-x86-64-universal", "stockfish",
                     "stockfish-windows-x86-64-universal.exe"),
        os.path.join("stockfish-windows-x86-64-universal",
                     "stockfish-windows-x86-64-universal.exe"),
        "stockfish.exe",
        os.path.join("stockfish", "stockfish.exe"),
    ],
    "patricia": [
        os.path.join("patricia", "patricia.exe"),
        os.path.join("patricia", "patricia_v3.exe"),
        "patricia.exe",
        "patricia_v3.exe",
        os.path.join("engines", "patricia.exe"),
    ],
}
ENGINE_ENV = {"stockfish": "STOCKFISH_PATH", "patricia": "PATRICIA_PATH"}
ENGINE_HINT = {
    "stockfish": ".\\bridge\\download_stockfish.ps1",
    "patricia": ".\\bridge\\download_patricia.ps1",
}


def find_engine(name, explicit=None):
    if explicit:
        return explicit if os.path.isfile(explicit) else None
    env = os.environ.get(ENGINE_ENV.get(name, ""))
    if env and os.path.isfile(env):
        return env
    here = os.path.dirname(os.path.abspath(__file__))
    bases = [here, os.path.dirname(here)]  # bridge/ ve repo koku
    for rel in ENGINE_CANDIDATES.get(name, []):
        for base in bases:
            p = os.path.join(base, rel)
            if os.path.isfile(p):
                return p
    return shutil.which(name) if name == "stockfish" else None


# Geriye donuk uyumluluk
def find_stockfish(explicit=None):
    return find_engine("stockfish", explicit)


class Stockfish:
    """Tek UCI sureci, kilitli; bir analiz bitince digeri baslar. (Stockfish/Patricia ortak sinif)"""

    def __init__(self, path, kind="stockfish"):
        self.path = path
        self.kind = kind
        self.lock = threading.Lock()
        self.proc = None
        self.lines = None
        self.engine_name = kind.capitalize()
        self.counter = 0

    def _start(self):
        self.counter += 1
        kwargs = dict(stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                      stderr=subprocess.DEVNULL, text=True, bufsize=1)
        if sys.platform.startswith("win"):
            kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW
        self.proc = subprocess.Popen([self.path], **kwargs)
        self.lines = queue.Queue()

        def reader():
            try:
                for line in self.proc.stdout:
                    self.lines.put(line.rstrip("\n"))
            except Exception:
                pass
            finally:
                self.lines.put(None)  # EOF

        threading.Thread(target=reader, daemon=True).start()
        self._send("uci")
        name = self._wait_for(lambda l: l.startswith("id name "), 10)
        if name:
            self.engine_name = name[len("id name "):].strip()
        self._send("isready")
        self._wait_for(lambda l: l == "readyok", 10)

    def _send(self, cmd):
        if self.proc and self.proc.stdin:
            self.proc.stdin.write(cmd + "\n")
            self.proc.stdin.flush()

    def _wait_for(self, pred, timeout):
        """pred tutan satiri (veya sure dolarsa None) doner; ara satirlari yutar."""
        deadline = time.time() + timeout
        while True:
            left = deadline - time.time()
            if left <= 0:
                return None
            try:
                line = self.lines.get(timeout=left)
            except queue.Empty:
                return None
            if line is None:  # surec oldu
                return None
            if pred(line):
                return line

    def ensure(self):
        if self.proc is None or self.proc.poll() is not None:
            self._start()

    def analyze(self, fen, movetime_ms=DEFAULT_MOVETIME_MS, depth=None, skill=None):
        with self.lock:
            self.ensure()
            if self.kind == "patricia":
                # Patricia: Skill_Level 1..20 zayiflatilmis, 21 = tam guc
                level = 21 if (skill is None or int(skill) >= 20) else max(1, int(skill))
                self._send(f"setoption name Skill_Level value {level}")
            elif skill is not None:
                self._send(f"setoption name Skill Level value {int(skill)}")
                self._send("setoption name UCI_LimitStrength value true")
            else:
                self._send("setoption name Skill Level value 20")
                self._send("setoption name UCI_LimitStrength value false")
            self._send(f"position fen {fen}")
            go = "go"
            if depth:
                go += f" depth {int(depth)}"
            else:
                go += f" movetime {max(1, int(movetime_ms))}"
            self._send(go)

            deadline = time.time() + (movetime_ms / 1000.0) + 15
            best_depth, score = None, None
            while time.time() < deadline:
                try:
                    line = self.lines.get(timeout=max(0.1, deadline - time.time()))
                except queue.Empty:
                    break
                if line is None:
                    self.proc = None
                    raise RuntimeError(f"{self.engine_name} sureci aniden kapandi")
                if line.startswith("info ") and (" depth " in line or " score " in line):
                    # Stockfish: "info depth 18 ... score cp 32 ..."
                    # Patricia:  "info multipv 1 depth 15 ... score cp 33 ..."
                    parts = line.split()
                    for i, tok in enumerate(parts[:-1]):
                        if tok == "depth":
                            try:
                                best_depth = int(parts[i + 1])
                            except ValueError:
                                pass
                        elif tok == "score" and i + 2 < len(parts):
                            score = f"{parts[i + 1]} {parts[i + 2]}"
                elif line.startswith("bestmove"):
                    parts = line.split()
                    bestmove = parts[1] if len(parts) > 1 else None
                    ponder = parts[3] if len(parts) > 3 else None
                    return {
                        "ok": True,
                        "bestmove": bestmove,
                        "ponder": ponder,
                        "depth": best_depth,
                        "score": score,  # UCI skoru: sira sahibinin gozunden, orn "cp 32" / "mate 3"
                        "engine": self.engine_name,
                        "fen": fen,
                    }
            raise TimeoutError(f"{self.engine_name} zaman asimi (bestmove gelmedi)")


def valid_fen(fen):
    if not isinstance(fen, str):
        return False
    parts = fen.strip().split()
    if len(parts) < 2 or len(parts) > 6:
        return False
    rows = parts[0].split("/")
    if len(rows) != 8:
        return False
    for row in rows:
        total = 0
        for ch in row:
            total += int(ch) if ch.isdigit() else 1
            if ch.isdigit() and ch == "0":
                return False
        if total != 8:
            return False
    return parts[1] in ("w", "b")


ENGINES = {}       # name -> Stockfish ornegi (acik UCI sureci)
ENGINE_PATHS = {}  # name -> exe yolu (veya None)
DEFAULTS = {"movetime": DEFAULT_MOVETIME_MS, "depth": None, "skill": None}


def get_engine(name):
    """Motor ornegini getir (exe varsa baslatir); yoksa None doner.

    Eksik motor her istege yeniden aranir: exe kopru calisirken indirilse bile bulunur.
    """
    if name in ENGINES:
        ENGINES[name].ensure()
        return ENGINES[name]
    path = ENGINE_PATHS.get(name) or find_engine(name)
    if not path:
        return None
    ENGINE_PATHS[name] = path
    inst = Stockfish(path, name)
    ENGINES[name] = inst
    inst.ensure()
    return inst


def engine_info(name):
    inst = ENGINES.get(name)
    path = ENGINE_PATHS.get(name) or find_engine(name)
    return {"available": bool(path), "path": path,
            "name": inst.engine_name if inst else None}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):  # sessiz ol; biz ozel log atiyoruz
        pass

    def _json(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _params(self):
        q = parse_qs(urlparse(self.path).query)
        flat = {k: v[0] for k, v in q.items()}
        if self.command == "POST":
            length = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(length).decode("utf-8", "replace").strip() if length else ""
            if raw:
                try:
                    data = json.loads(raw)
                    if isinstance(data, dict):
                        flat.update({k: v for k, v in data.items()})
                    else:
                        flat.setdefault("fen", raw)
                except json.JSONDecodeError:
                    flat.setdefault("fen", raw)  # govde duz FEN metni de olabilir
        return flat

    def _handle(self):
        path = urlparse(self.path).path.rstrip("/") or "/"
        if path == "/health":
            infos = {n: engine_info(n) for n in ENGINE_CANDIDATES}
            sf = infos.get("stockfish", {})
            return self._json(200, {"ok": True, "engines": infos,
                                     "engine": sf.get("name"), "stockfish": sf.get("path")})
        if path == "/":
            return self._json(200, {"ok": True,
                                    "engines": list(ENGINE_CANDIDATES),
                                    "usage": "POST /bestmove {fen, movetime, engine} | GET /health"})
        if path != "/bestmove":
            return self._json(404, {"ok": False, "error": "bilinmeyen yol: " + path})

        p = self._params()
        fen = p.get("fen")
        if not fen or not valid_fen(fen):
            return self._json(400, {"ok": False, "error": "gecersiz FEN", "fen": fen})
        try:
            movetime = int(p.get("movetime") or p.get("movetimeMs") or DEFAULTS["movetime"])
        except (TypeError, ValueError):
            movetime = DEFAULTS["movetime"]
        depth = p.get("depth") or DEFAULTS["depth"]
        skill = p.get("skill")
        depth = int(depth) if depth not in (None, "") else None
        skill = int(skill) if skill not in (None, "") else None
        engine_name = str(p.get("engine") or "stockfish").lower()
        if engine_name not in ENGINE_CANDIDATES:
            return self._json(400, {"ok": False, "error": "bilinmeyen engine: " + engine_name,
                                     "engines": list(ENGINE_CANDIDATES)})
        inst = get_engine(engine_name)
        if inst is None:
            return self._json(503, {"ok": False,
                                     "error": f"engine bulunamadi: {engine_name}",
                                     "engine": engine_name,
                                     "hint": ENGINE_HINT.get(engine_name)})

        t0 = time.time()
        try:
            result = inst.analyze(fen.strip(), movetime, depth, skill)
        except Exception as e:
            print(f"[error] {e}", flush=True)
            return self._json(500, {"ok": False, "error": str(e), "engine": engine_name})
        result["requested_engine"] = engine_name
        print(f"[{time.strftime('%H:%M:%S')}] [{engine_name}] {result['bestmove']} (depth={result['depth']}, "
              f"score={result['score']}, {int((time.time()-t0)*1000)}ms)  <-  {fen.strip()[:48]}...",
              flush=True)
        return self._json(200, result)

    do_GET = _handle
    do_POST = _handle


def main():
    global DEFAULTS
    ap = argparse.ArgumentParser(description="RoChess x Stockfish/Patricia koprusu")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=DEFAULT_PORT)
    ap.add_argument("--stockfish", default=None, help="stockfish exe yolu")
    ap.add_argument("--patricia", default=None, help="patricia exe yolu")
    ap.add_argument("--movetime", type=int, default=DEFAULT_MOVETIME_MS,
                    help="varsayilan dusunme suresi (ms)")
    args = ap.parse_args()

    DEFAULTS["movetime"] = args.movetime
    explicit = {"stockfish": args.stockfish, "patricia": args.patricia}
    found_any = False
    for name in ENGINE_CANDIDATES:
        path = find_engine(name, explicit[name])
        ENGINE_PATHS[name] = path
        if path:
            found_any = True
            inst = get_engine(name)
            print(f"{name} bulundu: {os.path.abspath(path)}", flush=True)
            print(f"Motor ({name}): {inst.engine_name}", flush=True)
        else:
            print(f"{name} bulunamadi (eksik; indirmek icin: {ENGINE_HINT[name]})", flush=True)
    if not found_any:
        print("HATA: Hicbir motor (stockfish/patricia) exe'si bulunamadi!\n"
              "  Powershell ile indirin (repo kokunden):\n"
              "    .\\bridge\\download_stockfish.ps1\n"
              "    .\\bridge\\download_patricia.ps1", file=sys.stderr)
        sys.exit(1)
    print(f"Kopru hazir: http://{args.host}:{args.port}/bestmove  (kapatmak icin Ctrl+C)", flush=True)
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nKapatiliyor...")
        for inst in list(ENGINES.values()):
            try:
                inst._send("quit")
            except Exception:
                pass


if __name__ == "__main__":
    main()
