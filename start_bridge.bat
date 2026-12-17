@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo RoChess x Stockfish 19 koprusu baslatiliyor (http://127.0.0.1:8765/bestmove)
python stockfish_bridge.py %*
pause
