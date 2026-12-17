#!/usr/bin/env python3
"""
RoChess! x Stockfish 19 - yerel koypru (bridge)

Roblox (executor) Lua scripti bu sunucuya localhost uzerinden FEN gonderir,
sunucu Stockfish'i UCI ile calistirir ve en iyi hamleyi JSON olarak doner.

Kurulum (repo kokunden):
    python bridge\\stockfish_bridge.py
    # Stockfish exe bulunamazsa:
    #   powershell -ExecutionPolicy Bypass -File .\\bridge\\download_stockfish.ps1

Kullanim:
    POST http://127.0.0.1:8765/bestmove     {"fen": "...", "movetime": 500}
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

# Aday Stockfish exe konumlari (bu dosyanin klasoru ve bir ust klasor = repo koku)
EXE_CANDIDATES = [
    "stockfish-windows-x86-64-universal.exe",
    os.path.join("stockfish", "stockfish-windows-x86-64-universal.exe"),
    os.path.join("stockfish-windows-x86-64-universal", "stockfish",
                 "stockfish-windows-x86-64-universal.exe"),
    os.path.join("stockfish-windows-x86-64-universal",
                 "stockfish-windows-x86-64-universal.exe"),
    "stockfish.exe",
    os.path.join("stockfish", "stockfish.exe"),
]


def find_stockfish(explicit=None):
    if explicit:
        return explicit if os.path.isfile(explicit) else None
    env = os.environ.get("STOCKFISH_PATH")
    if env and os.path.isfile(env):
        return env
    here = os.path.dirname(os.path.abspath(__file__))
    bases = [here, os.path.dirname(here)]  # bridge/ ve repo koku
    for rel in EXE_CANDIDATES:
        for base in bases:
            p = os.path.join(base, rel)
            if os.path.isfile(p):
                return p
    return shutil.which("stockfish")


class Stockfish:
    """Tek UCI sureci, kilitli; bir analiz bitince digeri baslar."""

    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()
        self.proc = None
        self.lines = None
        self.engine_name = "Stockfish"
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
            if skill is not None:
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
                    raise RuntimeError("Stockfish sureci aniden kapandi")
                if line.startswith("info depth"):
                    # ornek: info depth 18 ... score cp 32 ...
                    parts = line.split()
                    for i, tok in enumerate(parts[:-1]):
                        if tok == "depth":
                            try:
                                best_depth = int(parts[i + 1])
                            except ValueError:
                                pass
                        elif tok == "score":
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
            raise TimeoutError("Stockfish zaman asimi (bestmove gelmedi)")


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


SF = None  # Stockfish ornegi (main'de set edilir)
DEFAULTS = {"movetime": DEFAULT_MOVETIME_MS, "depth": None, "skill": None}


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
            return self._json(200, {"ok": True, "engine": SF.engine_name,
                                     "stockfish": SF.path})
        if path == "/":
            return self._json(200, {"ok": True, "engine": SF.engine_name,
                                    "usage": "POST /bestmove {fen, movetime} | GET /health"})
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

        t0 = time.time()
        try:
            result = SF.analyze(fen.strip(), movetime, depth, skill)
        except Exception as e:
            print(f"[error] {e}", flush=True)
            return self._json(500, {"ok": False, "error": str(e)})
        print(f"[{time.strftime('%H:%M:%S')}] {result['bestmove']} (depth={result['depth']}, "
              f"score={result['score']}, {int((time.time()-t0)*1000)}ms)  <-  {fen.strip()[:48]}...",
              flush=True)
        return self._json(200, result)

    do_GET = _handle
    do_POST = _handle


def main():
    global SF, DEFAULTS
    ap = argparse.ArgumentParser(description="RoChess x Stockfish 19 koprusu")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=DEFAULT_PORT)
    ap.add_argument("--stockfish", default=None, help="stockfish exe yolu")
    ap.add_argument("--movetime", type=int, default=DEFAULT_MOVETIME_MS,
                    help="varsayilan dusunme suresi (ms)")
    args = ap.parse_args()

    path = find_stockfish(args.stockfish)
    if not path:
        print("HATA: Stockfish exe bulunamadi!\n"
              "  Powershell ile indirin (repo kokunden):  .\\bridge\\download_stockfish.ps1\n"
              "  veya --stockfish <yol> verin.", file=sys.stderr)
        sys.exit(1)
    DEFAULTS["movetime"] = args.movetime
    SF = Stockfish(path)
    SF.ensure()
    print(f"Stockfish bulundu: {os.path.abspath(path)}", flush=True)
    print(f"Motor: {SF.engine_name}", flush=True)
    print(f"Kopru hazir: http://{args.host}:{args.port}/bestmove  (kapatmak icin Ctrl+C)", flush=True)
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nKapatiliyor...")
        try:
            SF._send("quit")
        except Exception:
            pass


if __name__ == "__main__":
    main()
