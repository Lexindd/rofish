--[[===========================================================================
    RoChess! x Stockfish 19   (Roblox / executor scripti)

    Ne yapar:
      1) Tahtanin anlik durumunu FEN'e cevirir
         (birincil yol: oyunun kendi Chess.Engine.getFen() sonucu,
          yedek yol: Board.Pieces gorsellerinden tahta okuma)
      2) Hamleyi motorlardan biriyle bulur:
         Best (varsayilan): once oyunun kendi Vortex sunucu motoru
           (loadstring-only, derinlik ~18-20) -> kopru/Stockfish -> dahili Luau.
         Aggressive: once Patricia (kopru) -> dahili agresif Luau modu.
      3) En iyi hamleyi F9 (Developer Console / cikti) penceresine yazar:
             [RoChess x Stockfish] En iyi hamle: e2e4 (e4)
         ve hamleyi tahtada, sag tikla cizilen plan oku olarak cizer.

    Calistirma (loadstring, tek satir):
      loadstring(game:HttpGet("https://raw.githubusercontent.com/Lexindd/rofish/main/main.lua"))()
      -- executor httpget kullaniyorsa:
      -- loadstring(httpget("https://raw.githubusercontent.com/Lexindd/rofish/main/main.lua"))()

    Ekstra kurulum gerekmez: Best modu oyunun motoruyla loadstring-only calisir.
    Stockfish/Patricia icin bilgisayarda kopruyu baslat (opsiyonel):
      python bridge\stockfish_bridge.py     (repo kokunden)
      (exe yoksa once:  powershell -ExecutionPolicy Bypass -File .\bridge\download_stockfish.ps1)

    Bot modu (loadstring'in altina yaz; her analizde yeniden okunur):
      ROFISH_BOT_MODE = "Best"        -- Stockfish: en iyi hamle
      ROFISH_BOT_MODE = "Aggressive"  -- Patricia: en agresif hamle
                                      -- (Patricia exe yoksa dahili agresif mod)

    Kullanim:
      - Sira sizdeyken hamle degisince otomatik analiz edip yazar.
      - RightShift tusu: sira kimde olursa olsun aninda analiz.
      - Yeniden calistirmak eski surumu durdurur. Durdurma:
            RoChessStockfish.stop()   -- executor konsolunda

    NOT: Bu bir executor scriptidir; `request`/`getgc` gibi executor
    fonksiyonlarina erisebilen bir ortamda calistirilmalidir.
===========================================================================]]

local CONFIG = {
    -- Bot modu: "Best" (Stockfish) | "Aggressive" (Patricia)
    -- Loadstring'in altina yazilan ROFISH_BOT_MODE degiskeni bunu ezer ve
    -- her analizde yeniden okunur (oturum ortasinda degistirilebilir).
    BotMode      = "Best",

    -- Oyunun kendi Vortex motoru (Best modunda birincil yol, loadstring-only):
    -- VortexBot.analyse sunucu motorunu kullanir (derinlik ~18-20), olmazsa
    -- oyunun yerel Bot motoruna duser. Kopru/Stockfish opsiyonel kalir.
    UseGameEngine     = true,
    GameEngineSeconds = 0.5, -- Vortex analyse zaman butcesi (sn)

    -- Kopru (stockfish_bridge.py) -----------------------------------------
    BridgeUrl    = "http://127.0.0.1:8765/bestmove",
    UseBridge    = true,     -- kopru varsa kullan; yoksa otomatik dahili motor (loadstring-only)
    BridgeProbeIntervalSec = 30, -- kopru kapaliyken yeniden yoklama araligi (sn)
    MovetimeMs   = 300,      -- motor dusunme suresi (ms)
    Depth        = nil,      -- ornegin 18; nil = MovetimeMs kullan
    SkillLevel   = nil,      -- 0..20, nil = tam guc (20)

    -- Dahili yedek motor ---------------------------------------------------
    FallbackDepth   = 4,     -- iterative deepening azami derinligi
    FallbackTimeMs  = 1000,  -- yedek motor zaman limiti
    AggressiveWindowCp = 150, -- en iyi skorun bu kadar icindeki hamleler arasindan en agresifi secilir
    AggressiveVerifyWindowCp = 100, -- oyun motoruyla dogrularken izin verilen puan kaybi (cp, beyaz acisindan)

    -- Otomatik analiz ------------------------------------------------------
    AutoAnalyze      = true,
    AutoOnlyMyTurn   = true, -- sadece benim siiramda otomatik analiz et
    PollInterval     = 0.2,  -- tahta kontrol araligi (sn)
    PlacementStableSec = 0.2, -- konum bu sure sabit kalinca analiz tetiklenir (tas kayma animasyonu filtrelenir)
    Hotkey           = Enum.KeyCode.RightShift,
    EngineScanCooldownSec = 2, -- canli Engine GC taramalari arasi minimum sure

    -- Tahta uzerinde ok (plan) ---------------------------------------------
    DrawArrow   = true,  -- en iyi hamleyi oyunun sag-tik oku olarak ciz
    ArrowColor  = nil,   -- nil: oyun temasi (turuncu); orn. Color3.fromRGB(80, 200, 80)
    ArrowAlpha  = nil,   -- nil: oyun varsayilani (0.2)

    -- Engine FEN'i bulunamazsa UI'dan kurulan FEN icin varsayilanlar ------
    FallbackSide = "auto",   -- "auto": hamle paritesinden tahmin et
}

--===========================================================================
-- Servisler / ortam
--===========================================================================
local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local LocalPlayer = Players.LocalPlayer

local genv = {}
if type(getgenv) == "function" then
    local ok, v = pcall(getgenv)
    if ok and type(v) == "table" then genv = v end
end

local TAG = "[RoChess x Stockfish]"
local function logMsg(msg) print(TAG .. " " .. msg) end
local function warnMsg(msg) warn(TAG .. " " .. msg) end

-- Bot modu her analizde okunur: loadstring altina yazilan
--   ROFISH_BOT_MODE = "Aggressive"   (veya "Best")
-- degiskeni burada yakalanir; hic/bos ise CONFIG.BotMode kullanilir.
local function currentBotMode()
    local m = nil
    if genv then m = genv.ROFISH_BOT_MODE end
    if type(m) ~= "string" or m == "" then m = CONFIG.BotMode end
    if type(m) == "string" then
        local low = m:lower()
        if low == "aggressive" or low == "patricia" or low == "aggro" then
            return "Aggressive"
        end
    end
    return "Best"
end

local lastWarnAt = {}
local function warnThrottled(key, msg, cooldown)
    cooldown = cooldown or 10
    local now = os.clock()
    if now - (lastWarnAt[key] or -1e9) < cooldown then return end
    lastWarnAt[key] = now
    warnMsg(msg)
end

-- Eski surumu durdur (cift calisma korumasi)
if genv.RoChessStockfish and genv.RoChessStockfish.stop then
    pcall(genv.RoChessStockfish.stop)
    print(TAG .. " Eski surum durduruldu, yeni surum yukleniyor...")
end

--===========================================================================
-- Satranc cekirdegi (FEN parse + legal hamle uretimi + SAN + arama)
-- Kare modeli: sq = rank*8 + file ; file 0='a' .. 7='h', rank 0=rank1 .. 7=rank8
-- Tas modeli:  pozitif = beyaz, negatif = siyah; mutlak: 1=p 2=n 3=b 4=r 5=q 6=k
--===========================================================================
local PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING = 1, 2, 3, 4, 5, 6
local ABS_BY_CHAR = { p = PAWN, n = KNIGHT, b = BISHOP, r = ROOK, q = QUEEN, k = KING }
local CHAR_BY_ABS = { [PAWN] = "p", [KNIGHT] = "n", [BISHOP] = "b", [ROOK] = "r", [QUEEN] = "q", [KING] = "k" }
local SAN_LETTER = { [KNIGHT] = "N", [BISHOP] = "B", [ROOK] = "R", [QUEEN] = "Q", [KING] = "K" }
local VALUES = { [PAWN] = 100, [KNIGHT] = 320, [BISHOP] = 330, [ROOK] = 500, [QUEEN] = 950, [KING] = 20000 }

local KNIGHT_OFFS = { { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 }, { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 } }
local KING_OFFS = { { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 } }
local ROOK_DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local BISHOP_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }

local sqFile, sqRank = {}, {}
for sq = 0, 63 do sqFile[sq] = sq % 8; sqRank[sq] = math.floor(sq / 8) end

local function sqName(sq)
    return string.char(97 + sqFile[sq]) .. tostring(sqRank[sq] + 1)
end
local function parseSq(s) -- "e4" -> sq
    if type(s) ~= "string" or #s < 2 then return nil end
    local fb = string.byte(s, 1)
    local rn = tonumber(string.sub(s, 2, 2))
    if not fb or not rn then return nil end
    local f = fb - 97
    local r = rn - 1
    if f < 0 or f > 7 or r < 0 or r > 7 then return nil end
    return r * 8 + f
end

local function isAttacked(board, sq, bySide)
    local f, r = sqFile[sq], sqRank[sq]
    -- piyonlar
    local pr = r - bySide
    if pr >= 0 and pr <= 7 then
        for _, df in ipairs({ -1, 1 }) do
            local pf = f + df
            if pf >= 0 and pf <= 7 and board[pr * 8 + pf + 1] == bySide * PAWN then
                return true
            end
        end
    end
    -- atlar
    for _, o in ipairs(KNIGHT_OFFS) do
        local nf, nr = f + o[1], r + o[2]
        if nf >= 0 and nf <= 7 and nr >= 0 and nr <= 7 and board[nr * 8 + nf + 1] == bySide * KNIGHT then
            return true
        end
    end
    -- kral
    for _, o in ipairs(KING_OFFS) do
        local nf, nr = f + o[1], r + o[2]
        if nf >= 0 and nf <= 7 and nr >= 0 and nr <= 7 and board[nr * 8 + nf + 1] == bySide * KING then
            return true
        end
    end
    -- kayan taslar
    for _, d in ipairs(ROOK_DIRS) do
        local nf, nr = f + d[1], r + d[2]
        while nf >= 0 and nf <= 7 and nr >= 0 and nr <= 7 do
            local p = board[nr * 8 + nf + 1]
            if p ~= 0 then
                if p == bySide * ROOK or p == bySide * QUEEN then return true end
                break
            end
            nf, nr = nf + d[1], nr + d[2]
        end
    end
    for _, d in ipairs(BISHOP_DIRS) do
        local nf, nr = f + d[1], r + d[2]
        while nf >= 0 and nf <= 7 and nr >= 0 and nr <= 7 do
            local p = board[nr * 8 + nf + 1]
            if p ~= 0 then
                if p == bySide * BISHOP or p == bySide * QUEEN then return true end
                break
            end
            nf, nr = nf + d[1], nr + d[2]
        end
    end
    return false
end

local function kingSqOf(board, side)
    for sq = 0, 63 do
        if board[sq + 1] == side * KING then return sq end
    end
    return nil
end
local function inCheck(state, side)
    local ksq = kingSqOf(state.board, side)
    if not ksq then return false end
    return isAttacked(state.board, ksq, -side)
end

local function fenToState(fen)
    if type(fen) ~= "string" then return nil end
    local placement, sideCh, castCh, epCh, halfCh, fullCh =
        fen:match("^([^%s]+)%s+(%a)%s+([^%s]+)%s+([^%s]+)%s+(%d+)%s+(%d+)$")
    if not placement then
        -- 4 parcali (yarim/fullmove eksik) FEN'lere de izin ver
        placement, sideCh, castCh, epCh = fen:match("^([^%s]+)%s+(%a)%s+([^%s]+)%s+([^%s]+)$")
        halfCh, fullCh = "0", "1"
    end
    if not placement then return nil end
    local st = { board = {}, side = (sideCh == "b") and -1 or 1, castling = 0,
                 ep = -1, half = tonumber(halfCh) or 0, full = tonumber(fullCh) or 1 }
    for i = 1, 64 do st.board[i] = 0 end
    local rank = 7
    for row in placement:gmatch("[^/]+") do
        local file = 0
        for i = 1, #row do
            local c = row:sub(i, i)
            if c:match("%d") then
                file = file + tonumber(c)
            else
                local abs = ABS_BY_CHAR[c:lower()]
                if not abs or file > 7 then return nil end
                st.board[rank * 8 + file + 1] = (c == c:upper()) and abs or -abs
                file = file + 1
            end
        end
        rank = rank - 1
    end
    if castCh then
        if castCh:find("K") then st.castling = st.castling + 1 end
        if castCh:find("Q") then st.castling = st.castling + 2 end
        if castCh:find("k") then st.castling = st.castling + 4 end
        if castCh:find("q") then st.castling = st.castling + 8 end
    end
    if epCh and epCh ~= "-" then st.ep = parseSq(epCh) or -1 end
    return st
end

local function placementToFen(fen) return (fen:match("^([^%s]+)") or "") end
local function sideCharOfFen(fen) return fen:match("^%S+%s+(%a)") end

-- hamleyi yeni duruma uygula (orijinal state degismez)
local function applyMove(st, mv)
    local nb = {}
    for i = 1, 64 do nb[i] = st.board[i] end
    local piece = nb[mv.f + 1]
    local captured = 0
    local isEp = mv.ep == true
    if isEp then
        local capSq = sqRank[mv.f] * 8 + sqFile[mv.t]
        captured = math.abs(nb[capSq + 1])
        nb[capSq + 1] = 0
    elseif nb[mv.t + 1] ~= 0 then
        captured = math.abs(nb[mv.t + 1])
    end
    nb[mv.f + 1] = 0
    nb[mv.t + 1] = (mv.promo and mv.promo ~= 0) and (st.side * mv.promo) or piece

    -- rok: kaleyi de tasi
    if mv.castle then
        if mv.t == 6 then nb[5 + 1] = nb[7 + 1]; nb[7 + 1] = 0         -- O-O beyaz: h1->f1
        elseif mv.t == 2 then nb[3 + 1] = nb[0 + 1]; nb[0 + 1] = 0     -- O-O-O beyaz: a1->d1
        elseif mv.t == 62 then nb[61 + 1] = nb[63 + 1]; nb[63 + 1] = 0 -- O-O siyah: h8->f8
        elseif mv.t == 58 then nb[59 + 1] = nb[56 + 1]; nb[56 + 1] = 0 end -- O-O-O siyah: a8->d8
    end

    local castling = st.castling
    if piece == KING then castling = castling - (castling % 4) end -- bit 1+2 dusur
    if piece == -KING then castling = castling % 4 end               -- bit 4+8 dusur, 1+2 koru
    -- kale hamlesi / kale dusmesi haklari dusurur: a1=0 h1=7 a8=56 h8=63
    if mv.f == 7 or mv.t == 7 then castling = castling - (castling % 2) end
    if mv.f == 0 or mv.t == 0 then castling = castling - (math.floor(castling / 2) % 2) * 2 end
    if mv.f == 63 or mv.t == 63 then castling = castling - (math.floor(castling / 4) % 2) * 4 end
    if mv.f == 56 or mv.t == 56 then castling = castling - (math.floor(castling / 8) % 2) * 8 end
    if castling < 0 then castling = 0 end

    local half = (math.abs(piece) == PAWN or captured ~= 0) and 0 or (st.half + 1)
    local full = st.full + (st.side == -1 and 1 or 0)
    local ep = -1
    if mv.dbl then ep = (sqRank[mv.f] + st.side) * 8 + sqFile[mv.f] end
    return { board = nb, side = -st.side, castling = castling, ep = ep, half = half, full = full }
end

local function genPseudo(st, capturesOnly)
    local moves = {}
    local board, side = st.board, st.side
    local function add(f, t, promo, flags)
        local mv = { f = f, t = t, promo = promo or 0,
                     ep = flags and flags.ep or false, dbl = flags and flags.dbl or false,
                     castle = flags and flags.castle or false }
        mv.cap = mv.ep and PAWN or math.abs(board[t + 1])
        table.insert(moves, mv)
    end
    for sq = 0, 63 do
        local p = board[sq + 1]
        if p ~= 0 and (p > 0) == (side > 0) then
            local abs = math.abs(p)
            local f, r = sqFile[sq], sqRank[sq]
            if abs == PAWN then
                local dir = side
                local r1 = r + dir
                local promoRank = (side == 1) and 7 or 0
                if r1 >= 0 and r1 <= 7 then
                    -- duz ilerleme
                    if board[r1 * 8 + f + 1] == 0 and not capturesOnly then
                        if r1 == promoRank then
                            for _, pr in ipairs({ QUEEN, ROOK, BISHOP, KNIGHT }) do add(sq, r1 * 8 + f, pr) end
                        else
                            add(sq, r1 * 8 + f)
                            local startRank = (side == 1) and 1 or 6
                            local r2 = r + 2 * dir
                            if r == startRank and board[r2 * 8 + f + 1] == 0 then
                                add(sq, r2 * 8 + f, 0, { dbl = true })
                            end
                        end
                    end
                    -- caprazlar (+ en-pas)
                    for _, df in ipairs({ -1, 1 }) do
                        local nf = f + df
                        if nf >= 0 and nf <= 7 then
                            local t = r1 * 8 + nf
                            local tp = board[t + 1]
                            if tp ~= 0 and (tp > 0) ~= (side > 0) then
                                if r1 == promoRank then
                                    for _, pr in ipairs({ QUEEN, ROOK, BISHOP, KNIGHT }) do add(sq, t, pr) end
                                else
                                    add(sq, t)
                                end
                            elseif t == st.ep then
                                local capSq = r * 8 + nf
                                if board[capSq + 1] == -side * PAWN then
                                    add(sq, t, 0, { ep = true })
                                end
                            end
                        end
                    end
                end
            elseif abs == KNIGHT or abs == KING then
                for _, o in ipairs(abs == KNIGHT and KNIGHT_OFFS or KING_OFFS) do
                    local nf, nr = f + o[1], r + o[2]
                    if nf >= 0 and nf <= 7 and nr >= 0 and nr <= 7 then
                        local t = nr * 8 + nf
                        local tp = board[t + 1]
                        if tp == 0 then
                            if not capturesOnly then add(sq, t) end
                        elseif (tp > 0) ~= (side > 0) then
                            add(sq, t)
                        end
                    end
                end
            else -- fil / kale / vezir
                local dirs = abs == BISHOP and BISHOP_DIRS or abs == ROOK and ROOK_DIRS or KING_OFFS
                for _, d in ipairs(dirs) do
                    local nf, nr = f + d[1], r + d[2]
                    while nf >= 0 and nf <= 7 and nr >= 0 and nr <= 7 do
                        local t = nr * 8 + nf
                        local tp = board[t + 1]
                        if tp == 0 then
                            if not capturesOnly then add(sq, t) end
                        else
                            if (tp > 0) ~= (side > 0) then add(sq, t) end
                            break
                        end
                        nf, nr = nf + d[1], nr + d[2]
                    end
                end
            end
        end
    end
    return moves
end

local function genLegal(st, capturesOnly)
    local moves = {}
    for _, mv in ipairs(genPseudo(st, capturesOnly)) do
        if not inCheck(applyMove(st, mv), st.side) then
            table.insert(moves, mv)
        end
    end
    -- rok (rok hamleleri pseudo/legal filtresinden ayri uretilir)
    if not capturesOnly then
        local board, side = st.board, st.side
        local home = (side == 1) and 0 or 56 -- e1=4, e8=60
        local eSq = home + 4
        if board[eSq + 1] == side * KING then
            local enemy = -side
            local kBit = (side == 1) and 1 or 4
            local qBit = kBit * 2
            if (math.floor(st.castling / kBit) % 2) == 1
                and board[home + 5 + 1] == 0 and board[home + 6 + 1] == 0
                and board[home + 7 + 1] == side * ROOK
                and not isAttacked(board, eSq, enemy)
                and not isAttacked(board, home + 5, enemy)
                and not isAttacked(board, home + 6, enemy) then
                table.insert(moves, { f = eSq, t = home + 6, promo = 0, castle = true, cap = 0 })
            end
            if (math.floor(st.castling / qBit) % 2) == 1
                and board[home + 3 + 1] == 0 and board[home + 2 + 1] == 0 and board[home + 1 + 1] == 0
                and board[home + 0 + 1] == side * ROOK
                and not isAttacked(board, eSq, enemy)
                and not isAttacked(board, home + 3, enemy)
                and not isAttacked(board, home + 2, enemy) then
                table.insert(moves, { f = eSq, t = home + 2, promo = 0, castle = true, cap = 0 })
            end
        end
    end
    return moves
end

-- Degerlendirme (beyaz lehine skor) ----------------------------------------
local function evalWhite(st)
    local score = 0
    local bishops = { 0, 0 }
    -- piyon sayilari [dosya][taraf] (0-7 beyaz, 8-15 siyah) + kale dosyalari
    local pawnCounts = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local rookFiles = {}
    for sq = 0, 63 do
        local p = st.board[sq + 1]
        if p ~= 0 then
            local abs = math.abs(p)
            local f, r = sqFile[sq], sqRank[sq]
            local sign = (p > 0) and 1 or -1
            local bonus = 0
            if abs == PAWN then
                local adv = (p > 0) and (r - 1) or (6 - r) -- ilerleme (kendi baslangicindan)
                bonus = math.max(0, adv) * 8
                if f == 3 or f == 4 then bonus = bonus + math.max(0, adv) * 3 end -- merkez piyonu
                local idx = ((p > 0) and f or (8 + f)) + 1
                pawnCounts[idx] = pawnCounts[idx] + 1
            elseif abs == KNIGHT then
                local cd = math.abs(f - 3.5) + math.abs(r - 3.5)
                bonus = math.floor((7 - cd) * 5)
            elseif abs == BISHOP then
                local cd = math.abs(f - 3.5) + math.abs(r - 3.5)
                bonus = math.max(0, math.floor((7 - cd) * 2))
                bishops[(p > 0) and 1 or 2] = bishops[(p > 0) and 1 or 2] + 1
            elseif abs == ROOK then
                bonus = ((p > 0 and r == 6) or (p < 0 and r == 1)) and 15 or 0
                table.insert(rookFiles, (p > 0) and f or (32 + f))
            elseif abs == KING then
                local homeRank = (p > 0) and 0 or 7
                if r == homeRank then bonus = -math.floor(math.abs(f - 3.5) * 4)
                else bonus = -math.floor((math.abs(f - 3.5) + math.abs(r - 3.5)) * 6) end
            end
            score = score + sign * (VALUES[abs] + bonus)
        end
    end
    -- piyon yapisi: ciftlesmis / izole piyon cezasi
    for sideIdx = 1, 2 do
        local sign = (sideIdx == 1) and 1 or -1
        local off = (sideIdx == 1) and 0 or 8
        for f = 0, 7 do
            local cnt = pawnCounts[off + f + 1]
            if cnt >= 2 then score = score - sign * (cnt - 1) * 12 end
            if cnt > 0 then
                local left = (f > 0) and pawnCounts[off + f] or 0
                local right = (f < 7) and pawnCounts[off + f + 2] or 0
                if left == 0 and right == 0 then score = score - sign * 10 end
            end
        end
    end
    -- kale dosyalari: yarim-acik / acik dosya bonusu
    for _, code in ipairs(rookFiles) do
        local isWhite = code < 32
        local f = isWhite and code or (code - 32)
        local sign = isWhite and 1 or -1
        local ownOff = isWhite and 0 or 8
        local oppOff = isWhite and 8 or 0
        if pawnCounts[ownOff + f + 1] == 0 then
            score = score + sign * 10
            if pawnCounts[oppOff + f + 1] == 0 then score = score + sign * 10 end
        end
    end
    if bishops[1] >= 2 then score = score + 30 end
    if bishops[2] >= 2 then score = score - 30 end
    return score
end

local MATE = 100000

local function orderMoves(moves, st, ply, ctx)
    for _, mv in ipairs(moves) do
        local s = 0
        if mv.cap and mv.cap ~= 0 then s = s + 10 * VALUES[mv.cap] - VALUES[math.abs(st.board[mv.f + 1])] / 10 end
        if mv.promo and mv.promo ~= 0 then s = s + 9000 + VALUES[mv.promo] end
        if ctx and ply then
            local tag = mv.f * 64 + mv.t
            local killers = ctx.killers and ctx.killers[ply]
            if killers then
                if tag == killers[1] then s = s + 3000
                elseif tag == killers[2] then s = s + 2000 end
            end
            if ctx.history then s = s + math.min(ctx.history[tag] or 0, 1500) end
        end
        mv._ord = s
    end
    table.sort(moves, function(a, b) return a._ord > b._ord end)
end

-- Fail-soft quiescence: return degeri her zaman o dugumun en iyi skoru;
-- kokteki alpha-beta penceresiyle birlikte dogru ve hizli calisir.
local function qsearch(st, alpha, beta, ply, ctx)
    local standPat = evalWhite(st) * st.side
    local inChk = inCheck(st, st.side)
    local best = inChk and -math.huge or standPat
    if not inChk then
        if standPat >= beta then return standPat end
        if standPat > alpha then alpha = standPat end
    end
    if ply >= 10 then return standPat end
    local moves = genLegal(st, not inChk)
    if #moves == 0 then
        if inChk then return -MATE + ply end
        return best
    end
    orderMoves(moves, st)
    for _, mv in ipairs(moves) do
        ctx.nodes = ctx.nodes + 1
        if ctx.nodes % 2048 == 0 and os.clock() > ctx.deadline then ctx.aborted = true end
        if ctx.aborted then return best end
        local ns = applyMove(st, mv)
        -- delta budama: vuruş, en iyi ihtimalle bile alpha'ya ulasamazsa atla (sah haric)
        local skip = false
        if not inChk and mv.cap and mv.cap ~= 0 and not (mv.promo and mv.promo ~= 0) then
            if standPat + VALUES[mv.cap] + 200 < alpha and not inCheck(ns, ns.side) then
                skip = true
            end
        end
        if not skip then
            local sc = -qsearch(ns, -beta, -alpha, ply + 1, ctx)
            if ctx.aborted then return best end
            if sc > best then best = sc end
            if sc > alpha then alpha = sc end
            if alpha >= beta then break end
        end
    end
    return best
end

local function negamax(st, depth, alpha, beta, ply, ctx)
    if depth <= 0 then return qsearch(st, alpha, beta, ply, ctx) end
    if st.half >= 100 then return 0 end
    local inChk = inCheck(st, st.side)
    -- null-move budama: sah degilken ve piyon disi tas varken "pas" gec; yine de beta'yı geciyorsa dal kesilir
    if depth >= 3 and ply > 0 and not inChk then
        local hasNM = false
        for i = 1, 64 do
            local p = st.board[i]
            if p ~= 0 then
                local a = math.abs(p)
                if a ~= PAWN and a ~= KING and (p > 0) == (st.side > 0) then hasNM = true break end
            end
        end
        if hasNM then
            local nullSt = { board = st.board, side = -st.side, castling = st.castling,
                             ep = -1, half = st.half + 1,
                             full = st.full + ((st.side == -1) and 1 or 0) }
            local nsc = -negamax(nullSt, depth - 3, -beta, -beta + 1, ply + 1, ctx)
            if ctx.aborted then return alpha end
            if nsc >= beta then return nsc end
        end
    end
    local moves = genLegal(st, false)
    if #moves == 0 then
        if inChk then return -MATE + ply end
        return 0
    end
    orderMoves(moves, st, ply, ctx)
    local best = -math.huge
    for _, mv in ipairs(moves) do
        ctx.nodes = ctx.nodes + 1
        if ctx.nodes % 2048 == 0 and os.clock() > ctx.deadline then ctx.aborted = true end
        if ctx.aborted then return best end
        local sc = -negamax(applyMove(st, mv), depth - 1, -beta, -alpha, ply + 1, ctx)
        if ctx.aborted then return best end
        if sc > best then best = sc end
        if sc > alpha then alpha = sc end
        if alpha >= beta then
            -- killer/history guncelle (sessiz hamleler icin)
            if (not mv.cap or mv.cap == 0) and not (mv.promo and mv.promo ~= 0) then
                local tag = mv.f * 64 + mv.t
                if ctx.killers then
                    ctx.killers[ply] = ctx.killers[ply] or {}
                    if ctx.killers[ply][1] ~= tag then
                        ctx.killers[ply][2] = ctx.killers[ply][1]
                        ctx.killers[ply][1] = tag
                    end
                end
                if ctx.history then ctx.history[tag] = (ctx.history[tag] or 0) + depth * depth end
            end
            break
        end
    end
    return best
end

local function moveToUci(mv)
    local s = sqName(mv.f) .. sqName(mv.t)
    if mv.promo and mv.promo ~= 0 then s = s .. CHAR_BY_ABS[mv.promo] end
    return s
end

-- Kok arama: iterative deepening, zaman limitine gore en son tamamlanan
-- derinligin sonucunu kullanir.
local function rootSearch(st, maxDepth, timeMs)
    local moves = genLegal(st, false)
    if #moves == 0 then return nil, nil, 0 end
    orderMoves(moves, st)
    local deadline = os.clock() + (timeMs or 1500) / 1000
    local bestMove, bestScore, doneDepth = moves[1], nil, 0
    local searchState = { killers = {}, history = {} }
    for depth = 1, maxDepth do
        local ctx = { nodes = 0, aborted = false, deadline = deadline,
                      killers = searchState.killers, history = searchState.history }
        local alpha = -math.huge
        local curBest, curScore = nil, -math.huge
        for _, mv in ipairs(moves) do
            if mv == bestMove then mv._ord = (mv._ord or 0) + 1e9 end
        end
        table.sort(moves, function(a, b) return (a._ord or 0) > (b._ord or 0) end)
        for _, mv in ipairs(moves) do
            -- kokte alpha-beta penceresi (fail-soft arama ile dogru hamle secimi)
            local sc = -negamax(applyMove(st, mv), depth - 1, -math.huge, -alpha, 1, ctx)
            if ctx.aborted then break end
            if sc > curScore then curScore, curBest = sc, mv end
            if sc > alpha then alpha = sc end
        end
        if not ctx.aborted and curBest then
            bestMove, bestScore, doneDepth = curBest, curScore, depth
            if alpha > MATE - 1000 then break end -- mat bulundu, erken cik
        end
        if ctx.aborted or os.clock() > deadline then break end
    end
    return bestMove, bestScore, doneDepth
end

-- Tum kok hamlelerini skorlayan arama (Aggressive modun havuzu icin).
-- Derinlik zaman dolmadan tamamlanamazsa bir onceki derinligin skorlari kullanilir.
local function rootSearchScored(st, maxDepth, timeMs)
    local moves = genLegal(st, false)
    if #moves == 0 then return nil, 0 end
    orderMoves(moves, st)
    local deadline = os.clock() + (timeMs or 1500) / 1000
    local scored, doneDepth = nil, 0
    local prevBest = moves[1]
    local searchState = { killers = {}, history = {} }
    for depth = 1, maxDepth do
        local ctx = { nodes = 0, aborted = false, deadline = deadline,
                      killers = searchState.killers, history = searchState.history }
        for _, mv in ipairs(moves) do
            if mv == prevBest then mv._ord = (mv._ord or 0) + 1e9 end
        end
        table.sort(moves, function(a, b) return (a._ord or 0) > (b._ord or 0) end)
        local cur, curBest, curScore = {}, nil, -math.huge
        local alpha = -math.huge
        for _, mv in ipairs(moves) do
            -- alpha penceresi: en iyi hamlenin skoru kesin, digerleri sinir degeri;
            -- havuz secimi (best-150cp) icin yeterli ve cok daha hizli
            local sc = -negamax(applyMove(st, mv), depth - 1, -math.huge, -alpha, 1, ctx)
            if ctx.aborted then break end
            table.insert(cur, { mv = mv, score = sc })
            if sc > curScore then curScore, curBest = sc, mv end
            if sc > alpha then alpha = sc end
        end
        if not ctx.aborted and #cur == #moves then
            scored, doneDepth, prevBest = cur, depth, curBest
            if curScore > MATE - 1000 then break end
        end
        if ctx.aborted or os.clock() > deadline then break end
    end
    return scored, doneDepth
end

-- Hamlenin agresiflik skoru: vuruş değeri, şah, terfi, rakip şaha yaklaşma,
-- piyon ilerletme, tehdit altındaki kareye fedakarca giriş, taş geliştirme.
local function aggressionScore(st, mv)
    local piece = st.board[mv.f + 1]
    if not piece or piece == 0 then return 0 end
    local abs = math.abs(piece)
    local score = 0
    local capVal = mv.cap or 0
    if capVal ~= 0 then score = score + VALUES[capVal] end
    if mv.promo and mv.promo ~= 0 then score = score + 300 end
    if mv.castle then score = score - 60 end
    local ns = applyMove(st, mv)
    if inCheck(ns, ns.side) then
        if #genLegal(ns, false) == 0 then score = score + 5000 else score = score + 150 end
    end
    local enemyKing = kingSqOf(ns.board, ns.side)
    if enemyKing and abs ~= KING then
        local dFrom = math.abs(sqFile[mv.f] - sqFile[enemyKing]) + math.abs(sqRank[mv.f] - sqRank[enemyKing])
        local dTo = math.abs(sqFile[mv.t] - sqFile[enemyKing]) + math.abs(sqRank[mv.t] - sqRank[enemyKing])
        score = score + (dFrom - dTo) * 12
        local enemyHalf = (st.side == 1 and sqRank[mv.t] >= 4) or (st.side == -1 and sqRank[mv.t] <= 3)
        if enemyHalf then score = score + 25 end
    end
    if abs == PAWN then
        local advFrom = (st.side == 1) and (sqRank[mv.f] - 1) or (6 - sqRank[mv.f])
        local advTo = (st.side == 1) and (sqRank[mv.t] - 1) or (6 - sqRank[mv.t])
        score = score + math.max(0, advTo - advFrom) * 15
        if mv.dbl then score = score + 20 end
    end
    if isAttacked(ns.board, mv.t, ns.side) then
        local myVal = VALUES[abs]
        local capValue = (capVal ~= 0) and VALUES[capVal] or 0
        if myVal > capValue then score = score + math.floor((myVal - capValue) * 0.3) end
    end
    if abs ~= PAWN and abs ~= KING
        and ((st.side == 1 and sqRank[mv.f] <= 1) or (st.side == -1 and sqRank[mv.f] >= 6)) then
        score = score + 15
    end
    return score
end

-- Patricia tarzi secim: en iyi skorun AggressiveWindowCp icindeki hamleler
-- arasindan en agresifini secer (mat varsa yalniz mat hamleleri arasindan).
local function rootSearchAggressive(st, maxDepth, timeMs)
    local scored, doneDepth = rootSearchScored(st, maxDepth, timeMs)
    if not scored or #scored == 0 then
        local mv, sc, d = rootSearch(st, 1, timeMs or 1500)
        if not mv then return nil, nil, 0, 0 end
        return mv, sc, d, aggressionScore(st, mv)
    end
    local bestScore, bestEntry = -math.huge, nil
    for _, e in ipairs(scored) do
        if e.score > bestScore then bestScore, bestEntry = e.score, e end
    end
    local window = CONFIG.AggressiveWindowCp or 150
    local isMate = bestScore > MATE - 1000
    local pick, pickAgg = nil, -math.huge
    for _, e in ipairs(scored) do
        local inPool = isMate and (e.score > MATE - 1000) or (not isMate and e.score >= bestScore - window)
        if inPool then
            local agg = aggressionScore(st, e.mv)
            e.agg = agg
            if isMate then
                if not pick or e.score > pick.score or (e.score == pick.score and agg > pickAgg) then
                    pick, pickAgg = e, agg
                end
            else
                if not pick or agg > pickAgg or (agg == pickAgg and e.score > pick.score) then
                    pick, pickAgg = e, agg
                end
            end
        end
    end
    if not pick then
        pick, pickAgg = bestEntry, aggressionScore(st, bestEntry.mv)
    end
    -- Agresiflik farki anlamli degilse en iyi hamleyi oyna (kucuk icin skor feda etme)
    if pick ~= bestEntry and not isMate then
        local bestAgg = aggressionScore(st, bestEntry.mv)
        if pickAgg < bestAgg + 80 then
            pick, pickAgg = bestEntry, bestAgg
        end
    end
    return pick.mv, pick.score, doneDepth, pickAgg
end

local function parseUciMove(st, uci)
    if type(uci) ~= "string" or #uci < 4 then return nil end
    local f = parseSq(uci:sub(1, 2))
    local t = parseSq(uci:sub(3, 4))
    local promoCh = uci:sub(5, 5):lower()
    local promoAbs = (promoCh ~= "") and ABS_BY_CHAR[promoCh] or 0
    if not f or not t then return nil end
    for _, mv in ipairs(genLegal(st, false)) do
        if mv.f == f and mv.t == t and (mv.promo or 0) == (promoAbs or 0) then
            return mv
        end
    end
    return nil
end

local function toSan(st, mv)
    if mv.castle then
        local base = (sqFile[mv.t] == 6) and "O-O" or "O-O-O"
        local ns = applyMove(st, mv)
        if #genLegal(ns, false) == 0 and inCheck(ns, ns.side) then return base .. "#" end
        if inCheck(ns, ns.side) then return base .. "+" end
        return base
    end
    local piece = st.board[mv.f + 1]
    local abs = math.abs(piece)
    local isCap = (mv.cap and mv.cap ~= 0) or mv.ep
    local parts = {}
    if abs == PAWN then
        if isCap then table.insert(parts, string.char(97 + sqFile[mv.f])) end
    else
        table.insert(parts, SAN_LETTER[abs])
        local others = {}
        for _, om in ipairs(genLegal(st, false)) do
            if om.f ~= mv.f and om.t == mv.t and math.abs(st.board[om.f + 1]) == abs then
                table.insert(others, om)
            end
        end
        if #others > 0 then
            local sameFile, sameRank = false, false
            for _, om in ipairs(others) do
                if sqFile[om.f] == sqFile[mv.f] then sameFile = true end
                if sqRank[om.f] == sqRank[mv.f] then sameRank = true end
            end
            if not sameFile then
                table.insert(parts, string.char(97 + sqFile[mv.f]))
            elseif not sameRank then
                table.insert(parts, tostring(sqRank[mv.f] + 1))
            else
                table.insert(parts, string.char(97 + sqFile[mv.f]) .. tostring(sqRank[mv.f] + 1))
            end
        end
    end
    if isCap then table.insert(parts, "x") end
    table.insert(parts, sqName(mv.t))
    if mv.promo and mv.promo ~= 0 then table.insert(parts, "=" .. SAN_LETTER[mv.promo]) end
    local ns = applyMove(st, mv)
    if #genLegal(ns, false) == 0 and inCheck(ns, ns.side) then
        table.insert(parts, "#")
    elseif inCheck(ns, ns.side) then
        table.insert(parts, "+")
    end
    return table.concat(parts)
end

local function perft(st, depth)
    if depth <= 0 then return 1 end
    local moves = genLegal(st, false)
    if depth == 1 then return #moves end
    local nodes = 0
    for _, mv in ipairs(moves) do
        nodes = nodes + perft(applyMove(st, mv), depth - 1)
    end
    return nodes
end

--===========================================================================
-- Tahta okuma: UI (Board.Pieces) + oyunun Engine FEN'i
--===========================================================================
local function findBoardGui()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local ui = pg and pg:FindFirstChild("ChessUI")
    local root = ui and ui:FindFirstChild("Root")
    return root and root:FindFirstChild("Board")
end

local function assetDigits(v)
    if type(v) == "number" then return string.format("%.0f", v) end
    if type(v) == "string" then return v:match("%d+") end
    return nil
end

-- Config.PIECE_IMAGES: "wP" -> asset id ; Sprites.rect(code) -> atlas Rect
local imageToFenChar, spriteOffsetToFenChar, spriteAssetIdStr
local imageMapsBuilt = false
local function buildImageMaps()
    if imageMapsBuilt then return end
    imageMapsBuilt = true
    imageToFenChar, spriteOffsetToFenChar = {}, {}
    local chessFolder = ReplicatedStorage:FindFirstChild("Chess")
    if not chessFolder then return end
    local okCfg, Config = pcall(require, chessFolder:FindFirstChild("Config"))
    if okCfg and type(Config) == "table" then
        spriteAssetIdStr = assetDigits(Config.SPRITE_ASSET_ID)
        if type(Config.PIECE_IMAGES) == "table" then
            for code, id in pairs(Config.PIECE_IMAGES) do
                local d = assetDigits(id)
                if d and #code == 2 then
                    local letter = code:sub(2, 2)
                    imageToFenChar[d] = (code:sub(1, 1) == "w") and letter:upper() or letter:lower()
                end
            end
        end
        local okSpr, Sprites = pcall(require, chessFolder:FindFirstChild("Sprites"))
        if okSpr and type(Sprites) == "table" and type(Sprites.rect) == "function" then
            for code in pairs(Config.PIECE_IMAGES or {}) do
                local okR, rect = pcall(Sprites.rect, code)
                if okR and rect and rect.Min then
                    local letter = code:sub(2, 2)
                    local ch = (code:sub(1, 1) == "w") and letter:upper() or letter:lower()
                    spriteOffsetToFenChar[string.format("%.0f,%.0f", rect.Min.X, rect.Min.Y)] = ch
                end
            end
        end
    end
end

local function identifyPiece(label)
    local imgId = assetDigits(label.Image)
    if not imgId then return nil end
    buildImageMaps()
    if spriteAssetIdStr and imgId == spriteAssetIdStr then
        local ok, off = pcall(function() return label.ImageRectOffset end)
        if ok and off then
            local key = string.format("%.0f,%.0f", off.X, off.Y)
            return spriteOffsetToFenChar[key]
        end
        return nil
    end
    return imageToFenChar[imgId]
end

local function roundHalf(x) return math.floor(x + 0.5) end

local function readCoords(boardGui)
    local fileByCol, rankByRow = {}, {}
    local coords = boardGui:FindFirstChild("Coords")
    if coords then
        for _, d in ipairs(coords:GetDescendants()) do
            if d:IsA("TextLabel") then
                local txt = d.Text:gsub("%s", "")
                local col = roundHalf(d.Position.X.Scale * 8)
                local row = roundHalf(d.Position.Y.Scale * 8)
                if txt:match("^[a-h]$") then
                    fileByCol[col] = string.byte(txt) - 97
                elseif txt:match("^[1-8]$") then
                    rankByRow[row] = tonumber(txt) - 1
                end
            end
        end
    end
    return fileByCol, rankByRow
end

-- Donenler: placement(FEN tahta kismi) | nil, myColor("w"/"b"), unknowns{}, pieceCount
local function uiPlacement(boardGui)
    local piecesFolder = boardGui:FindFirstChild("Pieces")
    if not piecesFolder then return nil, "w", {}, 0 end
    local fileByCol, rankByRow = readCoords(boardGui)
    local grid = {}
    for i = 1, 64 do grid[i] = "." end
    local unknowns, count = {}, 0
    for _, child in ipairs(piecesFolder:GetChildren()) do
        if child:IsA("ImageLabel") and child.Visible then
            local colF = child.Position.X.Scale * 8
            local rowF = child.Position.Y.Scale * 8
            local col, row = roundHalf(colF), roundHalf(rowF)
            local onGrid = math.abs(colF - col) < 0.25 and math.abs(rowF - row) < 0.25
            if col >= 0 and col <= 7 and row >= 0 and row <= 7 and onGrid then
                local file = fileByCol[col]
                if file == nil then file = col end
                local rank = rankByRow[row]
                if rank == nil then rank = 7 - row end
                local ch = identifyPiece(child)
                if ch then
                    grid[rank * 8 + file + 1] = ch
                    count = count + 1
                else
                    local d = assetDigits(child.Image)
                    if d then table.insert(unknowns, d) end
                end
            end
        end
    end
    -- FEN placement stringi
    local rows = {}
    for rank = 7, 0, -1 do
        local rowStr, empty = "", 0
        for file = 0, 7 do
            local ch = grid[rank * 8 + file + 1]
            if ch == "." then
                empty = empty + 1
            else
                if empty > 0 then rowStr = rowStr .. empty; empty = 0 end
                rowStr = rowStr .. ch
            end
        end
        if empty > 0 then rowStr = rowStr .. empty end
        table.insert(rows, rowStr)
    end
    local placement = table.concat(rows, "/")
    -- Yon: alt sira (row=7) rank1 ise beyaz bakis (ben beyazim), rank8 ise siyah
    local myColor = "w"
    if rankByRow[7] == 7 or rankByRow[0] == 0 then myColor = "b" end
    return placement, myColor, unknowns, count, grid
end

local function inferCastling(grid)
    local function at(file, rank) return grid[rank * 8 + file + 1] end
    local s = ""
    if at(4, 0) == "K" and at(7, 0) == "R" then s = s .. "K" end
    if at(4, 0) == "K" and at(0, 0) == "R" then s = s .. "Q" end
    if at(4, 7) == "k" and at(7, 7) == "r" then s = s .. "k" end
    if at(4, 7) == "k" and at(0, 7) == "r" then s = s .. "q" end
    return (s == "") and "-" or s
end

-- Oyunun canli Engine ornegini GC'de bul: ChessClient'in tuttugu engine,
-- :getFen() ile tam FEN (castling/en-passant/sira/halfmove dahil) doner.
local cachedEngine = nil
local engineModule = nil
local function getEngineModule()
    if engineModule then return engineModule end
    local chessFolder = ReplicatedStorage:FindFirstChild("Chess")
    local eng = chessFolder and chessFolder:FindFirstChild("Engine")
    if eng then
        local ok, m = pcall(require, eng)
        if ok and type(m) == "table" then engineModule = m end
    end
    return engineModule -- nil ise sonraki taramada tekrar denenir (zehirli cache yok)
end

-- Tek GC taramasi: hem canli Engine orneklerini hem BoardView ornegini bulur.
-- Iki ayri getgc() taramasi yerine tek gecis (tablo basina pcall yok).
local scanCache = { at = -1e9, engines = {} }
local cachedBoardView = nil

local function scanGameInstances(boardGui, force)
    local now = os.clock()
    if not force and now - scanCache.at < CONFIG.EngineScanCooldownSec then return end
    scanCache.at = now
    scanCache.engines = {}
    local wantLayer = boardGui and boardGui:FindFirstChild("Arrows")
    local bvMatch, bvFirst = nil, nil
    if type(getgc) == "function" then
        local Eng = getEngineModule()
        local okGc, gc = pcall(getgc, true)
        if okGc and type(gc) == "table" then
            for _, v in ipairs(gc) do
                if type(v) == "table" then
                    if type(rawget(v, "arrows")) == "table" then
                        local layer = rawget(v, "arrowLayer")
                        if typeof(layer) == "Instance" then
                            local mt = getmetatable(v)
                            local idx = mt and mt.__index
                            if type(idx) == "table" and type(idx.setArrow) == "function" then
                                if not bvFirst then bvFirst = v end
                                if wantLayer and layer == wantLayer then bvMatch = v end
                            end
                        end
                    elseif type(rawget(v, "board")) == "table"
                        and type(rawget(v, "side")) == "number"
                        and type(rawget(v, "castling")) == "number"
                        and type(rawget(v, "startFen")) == "string" then
                        local mt = getmetatable(v)
                        if Eng == nil or mt == Eng or (mt ~= nil and mt.__index == Eng) then
                            table.insert(scanCache.engines, v)
                        end
                    end
                end
            end
        end
    end
    cachedBoardView = bvMatch or bvFirst
end

local function collectEngineMatch(uiPlac)
    local best = nil
    for _, inst in ipairs(scanCache.engines) do
        local ok, fen = pcall(function() return inst:getFen() end)
        if ok and type(fen) == "string" and fen:find("/", 1, true) then
            if not uiPlac or placementToFen(fen) == uiPlac then
                local ply = rawget(inst, "ply") or 0
                if not best or ply > best.ply then best = { inst = inst, fen = fen, ply = ply } end
            end
        end
    end
    return best
end

local function findEngineFen(uiPlac, boardGui)
    -- once cache (oyun ayni ornegi guncelliyor olabilir; uyumsuzsa referansi tut)
    if cachedEngine then
        local ok, fen = pcall(function() return cachedEngine:getFen() end)
        if ok and type(fen) == "string" and (not uiPlac or placementToFen(fen) == uiPlac) then
            return fen
        end
    end
    local hit = collectEngineMatch(uiPlac)
    if hit then cachedEngine = hit.inst; return hit.fen end
    if os.clock() - scanCache.at < CONFIG.EngineScanCooldownSec then return nil end
    scanGameInstances(boardGui, true)
    hit = collectEngineMatch(uiPlac)
    if hit then cachedEngine = hit.inst; return hit.fen end
    -- Ilk tarama eslesme bulamazsa bir nefes bekleyip bir kez daha dene:
    -- oyun canli Engine ornegini her an (yeniden) yaratiyor olabilir.
    task.wait(0.5)
    scanGameInstances(boardGui, true)
    hit = collectEngineMatch(uiPlac)
    if hit then cachedEngine = hit.inst; return hit.fen end
    return nil
end

local function scanEngineCandidates()
    scanGameInstances(nil, true)
    local out = {}
    for _, inst in ipairs(scanCache.engines) do
        local ok, fen = pcall(function() return inst:getFen() end)
        if ok and type(fen) == "string" then
            table.insert(out, { inst = inst, fen = fen,
                                placement = placementToFen(fen),
                                ply = rawget(inst, "ply") or 0 })
        end
    end
    return out
end

-- Tam FEN cozumu ------------------------------------------------------------
local assumedSide = "w" -- yedek UI yonteminde hamle paritesi takibi
local assumedSideTrusted = false -- Engine FEN'i bir kez gorulunce parite guvenilir olur

local function resolveFen(boardGui)
    local placement, myColor, unknowns, count, grid = uiPlacement(boardGui)
    buildImageMaps()
    if placement and count >= 2 then
        local engFen = findEngineFen(placement, boardGui)
        if engFen then
            local side = sideCharOfFen(engFen) or "w"
            assumedSide, assumedSideTrusted = side, true
            return engFen, "oyun Engine.getFen()", side, myColor, true
        end
    end
    -- UI okunamadiysa (orn. atlas set): en yuksek ply'li canli engine
    if not placement or (count < 2 and #unknowns > 0) then
        local engFen = findEngineFen(nil, boardGui)
        if engFen then
            local side = sideCharOfFen(engFen) or "w"
            assumedSide, assumedSideTrusted = side, true
            return engFen, "oyun Engine.getFen() (UI dogrulamasiz)",
                   side, myColor or "w", true
        end
    end
    if placement then
        if #unknowns > 0 then
            warnThrottled("unknownPieces",
                "Bilinmeyen tas gorseli (" .. #unknowns .. " tas, ilk: " .. tostring(unknowns[1]) ..
                "). Tas seti atlas tabanli olabilir; Engine FEN'i bulunamadigi icin UI yedegi kullaniliyor.", 30)
        end
        local side = CONFIG.FallbackSide
        local trusted = assumedSideTrusted
        if side == "auto" or side == nil then
            if placement == "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR" then
                side, trusted = "w", true -- baslangic konumunda sira her zaman beyaz
            else
                side = assumedSide
            end
        end
        local castling = grid and inferCastling(grid) or "-"
        local fen = placement .. " " .. side .. " " .. castling .. " - 0 1"
        return fen, "UI yedegi (side=" .. side .. " varsayilan)", side, myColor, trusted
    end
    return nil, nil, nil, myColor, false
end

--===========================================================================
-- Tahtada plan oku: oyunun BoardView:setArrow API'si (sag-tik oku ile ayni)
-- BoardView kare numarasi: squareAt() cebirsel kareyi rank*8+file+1 olarak
-- doner (a1=1 .. h8=64); bizim sq (0 tabanli) + 1 buna denk gelir.
-- Ok anahtari "u" ile baslar: oyun clearAnnotations() ile hamlede temizler.
--===========================================================================
local ARROW_KEY = "ubestmove"

local function boardViewIsValid(bv, wantLayer)
    if not bv or type(bv) ~= "table" then return false end
    local layer = rawget(bv, "arrowLayer")
    if type(rawget(bv, "arrows")) ~= "table" then return false end
    if typeof(layer) ~= "Instance" or layer.Parent == nil then return false end
    if wantLayer ~= nil and layer ~= wantLayer then return false end
    return true
end

local function findBoardView(boardGui)
    local wantLayer = boardGui and boardGui:FindFirstChild("Arrows")
    if boardViewIsValid(cachedBoardView, wantLayer) then return cachedBoardView end
    -- birlesik tarama (Engine taramasiyla ayni gecis/cache'i kullanir)
    scanGameInstances(boardGui, false)
    if boardViewIsValid(cachedBoardView, wantLayer) then return cachedBoardView end
    if os.clock() - scanCache.at < CONFIG.EngineScanCooldownSec then return nil end
    scanGameInstances(boardGui, true)
    if boardViewIsValid(cachedBoardView, wantLayer) then return cachedBoardView end
    return nil
end

local function drawBestArrow(boardGui, fromSq, toSq)
    local bv = findBoardView(boardGui)
    if not bv then
        warnThrottled("noBoardView", "BoardView ornegi bulunamadi, ok cizilemedi.", 15)
        return false
    end
    local ok, err = pcall(function()
        bv:setArrow(ARROW_KEY, fromSq + 1, toSq + 1, CONFIG.ArrowColor, CONFIG.ArrowAlpha)
    end)
    if not ok then
        warnThrottled("drawArrowErr", "Ok cizilemedi: " .. tostring(err), 15)
        return false
    end
    return true
end

local function clearBestArrow()
    if cachedBoardView then
        pcall(function() cachedBoardView:setArrow(ARROW_KEY, nil) end)
    end
end

--===========================================================================
-- Kopru (stockfish_bridge.py) ile iletisim
--===========================================================================
local function executorFn(...)
    for _, name in ipairs({ ... }) do
        local f = genv[name]
        if type(f) == "function" then return f end
        local ok, v = pcall(function() return _G[name] end)
        if ok and type(v) == "function" then return v end
    end
    return nil
end

local function parseBestMoveBody(body)
    if type(body) ~= "string" then return nil end
    local ok, dec = pcall(function() return HttpService:JSONDecode(body) end)
    if ok and type(dec) == "table" and type(dec.bestmove) == "string" then
        return { uci = dec.bestmove, depth = dec.depth, score = dec.score, engine = dec.engine }
    end
    local bm = body:match('"bestmove"%s*:%s*"([^"]*)"')
    if bm and bm ~= "" and bm ~= "null" then
        return {
            uci = bm,
            depth = tonumber(body:match('"depth"%s*:%s*(%d+)')),
            score = body:match('"score"%s*:%s*"([^"]*)"'),
            engine = body:match('"engine"%s*:%s*"([^"]*)"'),
        }
    end
    return nil
end

--===========================================================================
-- Kopru yoklama (loadstring-only deneyimi):
-- Kopru kapaliyken her analizde baglanmayi beklemeden dogrudan dahili motora
-- duseriz (request'in ~2 sn'lik connect timeout'una her hamlede takilmamak icin).
-- Kopru sonradan acilirsa periyodik yoklama ile otomatik yakalanir.
--===========================================================================
local bridgeState = "unknown" -- unknown | up | down
local bridgeEngines = {} -- [motor adi] = true/false (health yanitindan)
local bridgeProbeInFlight = false
local lastBridgeProbe = -1e9

local function bridgeHealthUrl()
    return (CONFIG.BridgeUrl:gsub("/bestmove/?$", "/health"))
end

local function probeBridge()
    if bridgeProbeInFlight or not CONFIG.UseBridge then return end
    bridgeProbeInFlight = true
    task.spawn(function()
        local up = false
        local engines = {}
        local body = nil
        local fn = executorFn("request", "http_request", "httprequest")
        if type(fn) == "function" then
            local ok, resp = pcall(fn, { Url = bridgeHealthUrl(), Method = "GET" })
            if ok and type(resp) == "table" and type(resp.Body) == "string"
                and (resp.StatusCode == nil or resp.StatusCode == 200) then
                body = resp.Body
            end
        else
            local httpgetFn = executorFn("httpget", "HttpGet", "http_get")
            if type(httpgetFn) == "function" then
                local ok, respBody = pcall(httpgetFn, bridgeHealthUrl())
                if ok and type(respBody) == "string" then body = respBody end
            end
        end
        if body then
            local okDec, dec = pcall(function() return HttpService:JSONDecode(body) end)
            if okDec and type(dec) == "table" and dec.ok == true then
                up = true
                if type(dec.engines) == "table" then
                    for name, info in pairs(dec.engines) do
                        if type(info) == "table" then engines[name] = (info.available == true) end
                    end
                end
            end
        end
        bridgeProbeInFlight = false
        lastBridgeProbe = os.clock()
        local prev = bridgeState
        if up then
            bridgeState = "up"
            bridgeEngines = engines
            if prev ~= "up" then
                local parts = {}
                if engines.stockfish ~= false then table.insert(parts, "Stockfish") end
                if engines.patricia == true then table.insert(parts, "Patricia") end
                logMsg("Kopru bulundu (" .. table.concat(parts, ", ") .. ") - motor modu aktif.")
            end
        else
            bridgeState = "down"
            bridgeEngines = {}
            if prev == "up" then
                warnMsg("Kopru koptu, dahili motor moduna gecildi.")
            elseif prev == "unknown" then
                logMsg("Kopru bulunamadi - loadstring-only mod (oyun motoru/dahili motor). Tam guc icin repo kokunden: python bridge\\stockfish_bridge.py")
            end
        end
    end)
end

local function bridgeEngineAvailable(engineName)
    local v = bridgeEngines[engineName]
    if v == nil then return true end -- health parse edilemediyse motoru var say, deneme yapar
    return v
end

-- Oyun motoru skorlari beyaz acisindan (white POV) gelir; karsilastirma icin cp'ye cevirir.
local function whitePovScore(res)
    if type(res) ~= "table" then return nil end
    if res.mate ~= nil then
        local m = tonumber(res.mate)
        if m ~= nil then
            if m == 0 then return tonumber(res.score) or -30000 end
            if m > 0 then return 30000 - m * 100 end
            return -30000 - m * 100
        end
    end
    return tonumber(res.score)
end

local function stateToFen(st)
    local rows = {}
    for rank = 7, 0, -1 do
        local row, empty = "", 0
        for file = 0, 7 do
            local p = st.board[rank * 8 + file + 1]
            if p == 0 then
                empty = empty + 1
            else
                if empty > 0 then row = row .. empty empty = 0 end
                local ch = CHAR_BY_ABS[math.abs(p)]
                row = row .. ((p > 0) and ch:upper() or ch)
            end
        end
        if empty > 0 then row = row .. empty end
        table.insert(rows, row)
    end
    local cast = ""
    if math.floor(st.castling / 1) % 2 == 1 then cast = cast .. "K" end
    if math.floor(st.castling / 2) % 2 == 1 then cast = cast .. "Q" end
    if math.floor(st.castling / 4) % 2 == 1 then cast = cast .. "k" end
    if math.floor(st.castling / 8) % 2 == 1 then cast = cast .. "q" end
    if cast == "" then cast = "-" end
    local ep = (st.ep ~= nil and st.ep >= 0) and sqName(st.ep) or "-"
    return table.concat(rows, "/") .. " " .. ((st.side == 1) and "w" or "b") .. " " .. cast
        .. " " .. ep .. " " .. tostring(st.half or 0) .. " " .. tostring(st.full or 1)
end

-- Oyunun kendi motoru: VortexBot.analyse(startFen, moves, seconds)
-- Sunucu (VortexAnalyse remote) -> {best, score, mate, depth, nodes}
-- Sunucu yanit vermezse modulun kendisi yerel Bot.analyse'e duser.
-- Donus: {uci, depth, score(metin), engine} | "terminal" | nil
local vortexBotModule = nil
local function gameEngineAnalyse(fen)
    if not CONFIG.UseGameEngine then return nil end
    if not vortexBotModule then
        local chessFolder = ReplicatedStorage:FindFirstChild("Chess")
        local mod = chessFolder and chessFolder:FindFirstChild("VortexBot")
        if not mod then return nil end
        local ok, m = pcall(require, mod)
        if not ok or type(m) ~= "table" or type(m.analyse) ~= "function" then return nil end
        vortexBotModule = m
    end
    local ok, res = pcall(function()
        return vortexBotModule.analyse(fen, {}, CONFIG.GameEngineSeconds or 0.5)
    end)
    if not ok or type(res) ~= "table" then return nil end
    if res.terminal ~= nil and res.best == nil then return "terminal" end
    if type(res.best) ~= "string" then return nil end
    -- Skor beyaz acisindan gelir; gosterim icin sira sahibinin acisina cevir
    local sign = (sideCharOfFen(fen) == "b") and -1 or 1
    local scoreTxt = nil
    if res.mate ~= nil then
        scoreTxt = "mate " .. tostring(math.floor((tonumber(res.mate) or 0) * sign))
    elseif res.score ~= nil then
        scoreTxt = "cp " .. tostring(sign * math.floor(tonumber(res.score) or 0))
    end
    return { uci = res.best, depth = tonumber(res.depth), score = scoreTxt,
             whiteScore = whitePovScore(res), mate = tonumber(res.mate),
             engine = "oyun Vortex motoru" }
end

-- Oyunun yerel Bot motoru (sunucuya gitmeden): hizli dogrulama icin.
-- Donus: {uci, depth, whiteScore} | "terminal" | nil
local botModule = nil
local function localBotAnalyse(fen, seconds)
    if not botModule then
        local chessFolder = ReplicatedStorage:FindFirstChild("Chess")
        local mod = chessFolder and chessFolder:FindFirstChild("Bot")
        if not mod then return nil end
        local okM, m = pcall(require, mod)
        if not okM or type(m) ~= "table" or type(m.analyse) ~= "function" then return nil end
        botModule = m
    end
    local ok, res = pcall(function() return botModule.analyse(fen, {}, seconds or 0.25) end)
    if not ok or type(res) ~= "table" then return nil end
    if res.terminal ~= nil and res.best == nil then return "terminal" end
    if type(res.best) ~= "string" then return nil end
    return { uci = res.best, depth = tonumber(res.depth), whiteScore = whitePovScore(res) }
end

-- Agresif adaylari oyunun yerel motoruyla dogrula: en agresif aday, oyun motorunun
-- en iyi hamlesine gore AggressiveVerifyWindowCp'den fazla kaybettirmiyorsa kabul edilir.
local function verifiedAggressivePick(st, gameBestUci, gameBestWhiteScore)
    if gameBestWhiteScore == nil then return nil end
    if gameBestWhiteScore < -25000 then return nil end -- mat oluyoruz; en iyiyi oyna, agresiflik arama
    local scored, doneDepth = rootSearchScored(st, CONFIG.FallbackDepth, CONFIG.FallbackTimeMs)
    if not scored or #scored == 0 then return nil end
    local bestScoreSide = -math.huge
    for _, e in ipairs(scored) do if e.score > bestScoreSide then bestScoreSide = e.score end end
    local cands = {}
    for _, e in ipairs(scored) do
        if moveToUci(e.mv) ~= gameBestUci and e.score >= bestScoreSide - 200 then
            e.agg = aggressionScore(st, e.mv)
            table.insert(cands, e)
        end
    end
    table.sort(cands, function(a, b) return a.agg > b.agg end)
    local window = CONFIG.AggressiveVerifyWindowCp or 100
    local isMateForUs = gameBestWhiteScore > 25000
    for i = 1, math.min(2, #cands) do
        local e = cands[i]
        local resFen = stateToFen(applyMove(st, e.mv))
        local v = localBotAnalyse(resFen, 0.25)
        if v == "terminal" then
            -- hamleden sonra rakip mat: biz kazandik
            local ws = (st.side == 1) and 30000 or -30000
            if ws >= gameBestWhiteScore - window then
                return { mv = e.mv, uci = moveToUci(e.mv), whiteScore = ws, depth = doneDepth, agg = e.agg }
            end
        elseif type(v) == "table" and v.whiteScore ~= nil then
            local okMate = (not isMateForUs) or (v.whiteScore > 25000)
            if okMate and v.whiteScore >= gameBestWhiteScore - window then
                return { mv = e.mv, uci = moveToUci(e.mv), whiteScore = v.whiteScore, depth = doneDepth, agg = e.agg }
            end
        end
    end
    return nil
end

local function bridgeBestMove(fen, engineName)
    if fen:find('"') or fen:find("\\") then return nil, "gecersiz FEN karakteri" end
    if engineName ~= "patricia" and engineName ~= "stockfish" then engineName = "stockfish" end
    local body = string.format('{"fen":"%s","movetime":%d,"engine":"%s"', fen, CONFIG.MovetimeMs, engineName)
    if CONFIG.Depth then body = body .. string.format(',"depth":%d', CONFIG.Depth) end
    if CONFIG.SkillLevel then body = body .. string.format(',"skill":%d', CONFIG.SkillLevel) end
    body = body .. "}"

    local fn = executorFn("request", "http_request", "httprequest")
    if type(fn) == "function" then
        local ok, resp = pcall(fn, {
            Url = CONFIG.BridgeUrl, Method = "POST",
            Headers = { ["Content-Type"] = "application/json" }, Body = body,
        })
        if ok and type(resp) == "table" and type(resp.Body) == "string" then
            if resp.StatusCode and resp.StatusCode ~= 200 then
                return nil, "kopru HTTP " .. tostring(resp.StatusCode) .. ": " .. resp.Body:sub(1, 120)
            end
            local r = parseBestMoveBody(resp.Body)
            if r then return r end
            return nil, "kopru cevabi cozumlenemedi: " .. resp.Body:sub(1, 120)
        end
        return nil, "request hata: " .. tostring(resp)
    end

    local httpgetFn = executorFn("httpget", "HttpGet", "http_get")
    if type(httpgetFn) == "function" then
        local enc = HttpService:UrlEncode(fen)
        local url = CONFIG.BridgeUrl .. "?fen=" .. enc .. "&movetime=" .. tostring(CONFIG.MovetimeMs)
            .. "&engine=" .. engineName
        if CONFIG.Depth then url = url .. "&depth=" .. tostring(CONFIG.Depth) end
        if CONFIG.SkillLevel then url = url .. "&skill=" .. tostring(CONFIG.SkillLevel) end
        local ok, respBody = pcall(httpgetFn, url)
        if ok and type(respBody) == "string" then
            local r = parseBestMoveBody(respBody)
            if r then return r end
            return nil, "kopru cevabi cozumlenemedi: " .. respBody:sub(1, 120)
        end
        return nil, "httpget hata: " .. tostring(respBody)
    end
    return nil, "executor'da request/httpget bulunamadi"
end

--===========================================================================
-- Analiz
--===========================================================================
local running, inFlight, lastAnalyzedFen = true, false, nil
local analyzeNow -- forward

local function doAnalyze(reason)
    local boardGui = findBoardGui()
    if not boardGui then
        warnThrottled("noBoard", "Tahta bulunamadi (ChessUI.Root.Board). RoChess! masada oldugunu kontrol et.", 15)
        return
    end
    local fen, source = resolveFen(boardGui)
    if not fen then
        warnThrottled("noFen", "FEN uretilemedi (tahta okunamadi).", 15)
        return
    end
    logMsg("FEN (" .. tostring(source) .. "): " .. fen)
    local st = fenToState(fen)
    if not st then
        warnMsg("FEN cozumlenemedi, analiz iptal: " .. fen)
        return
    end

    local mode = currentBotMode()
    local engineParam = (mode == "Aggressive") and "patricia" or "stockfish"
    local bestUci, bestMove, note, depthTxt, scoreTxt = nil, nil, nil, "?", "?"
    local bridgeErr = nil
    local bridgeAttempted = false
    -- 1) Aggressive: once gercek Patricia (kopru varsa)
    if mode == "Aggressive" and CONFIG.UseBridge and bridgeState == "up" and bridgeEngineAvailable("patricia") then
        bridgeAttempted = true
        local res, err = bridgeBestMove(fen, "patricia")
        if res and res.uci == "(none)" then
            clearBestArrow()
            warnMsg("Yasal hamle bulunamadi (mat veya pat; oyun bitmis olabilir).")
            return
        elseif res then
            bestUci = res.uci
            bestMove = parseUciMove(st, bestUci)
            note = (res.engine or "Patricia") .. " (kopru)"
            depthTxt = res.depth and tostring(res.depth) or "?"
            scoreTxt = res.score and tostring(res.score) or "?"
        else
            bridgeErr = err
            bridgeState = "down"
            bridgeEngines = {}
            lastBridgeProbe = os.clock()
        end
    end
    -- 2) Oyunun Vortex motoru: Best -> en iyi hamle; Aggressive -> dogrulanmis agresif, yoksa en iyi hamle
    if not bestUci and CONFIG.UseGameEngine then
        local gres = gameEngineAnalyse(fen)
        if gres == "terminal" then
            clearBestArrow()
            warnMsg("Yasal hamle bulunamadi (mat veya pat; oyun bitmis olabilir).")
            return
        elseif type(gres) == "table" then
            local pickedAgg = nil
            if mode == "Aggressive" then
                pickedAgg = verifiedAggressivePick(st, gres.uci, gres.whiteScore)
            end
            if pickedAgg then
                bestUci = pickedAgg.uci
                bestMove = pickedAgg.mv
                note = "oyun motoru + agresif dogrulama (Bot)"
                depthTxt = tostring(pickedAgg.depth or "?")
                local sign = (st.side == 1) and 1 or -1
                scoreTxt = "cp " .. tostring(sign * pickedAgg.whiteScore)
                    .. " (dogrulanmis, agresiflik " .. tostring(pickedAgg.agg or 0) .. ")"
            else
                bestUci = gres.uci
                bestMove = parseUciMove(st, bestUci)
                note = gres.engine .. ((mode == "Aggressive") and " (agresif hamle dogrulanamadi, en iyi hamle)" or "")
                depthTxt = gres.depth and tostring(gres.depth) or "?"
                scoreTxt = gres.score or "?"
            end
        end
    end
    -- 2) Kopru: Best -> Stockfish, Aggressive -> Patricia (varsa ve henuz hamle yoksa)
    if not bestUci and CONFIG.UseBridge and bridgeState == "up" and bridgeEngineAvailable(engineParam) then
        bridgeAttempted = true
        local res, err = bridgeBestMove(fen, engineParam)
        if res and res.uci == "(none)" then
            -- mat/pat: yasal hamle yok
            clearBestArrow()
            warnMsg("Yasal hamle bulunamadi (mat veya pat; oyun bitmis olabilir).")
            return
        elseif res then
            bestUci = res.uci
            bestMove = parseUciMove(st, bestUci)
            note = (res.engine or engineParam) .. " (kopru)"
            depthTxt = res.depth and tostring(res.depth) or "?"
            scoreTxt = res.score and tostring(res.score) or "?"
        else
            bridgeErr = err
            -- kopru aniden dustu: sonraki analizlerde beklemeden dahili motora dus,
            -- yoklama 30 sn sonra yeniden denenecek
            bridgeState = "down"
            bridgeEngines = {}
            lastBridgeProbe = os.clock()
        end
    end

    if not bestUci then
        if bridgeAttempted then
            if mode == "Aggressive" then
                warnThrottled("bridgeDownAgg",
                    "Patricia/kopruye ulasilamadi (" .. tostring(bridgeErr) ..
                    "). Dahili agresif moda geciliyor. Kopru icin (repo kokunden): python bridge\\stockfish_bridge.py", 15)
            else
                warnThrottled("bridgeDown",
                    "Kopruye ulasilamadi (" .. tostring(bridgeErr) ..
                    "). Dahili Luau motoruna geciliyor. Kopru icin (repo kokunden): python bridge\\stockfish_bridge.py", 15)
            end
        end
        local mv, sc, d, agg = nil, nil, 0, nil
        if mode == "Aggressive" then
            mv, sc, d, agg = rootSearchAggressive(st, CONFIG.FallbackDepth, CONFIG.FallbackTimeMs)
        else
            mv, sc, d = rootSearch(st, CONFIG.FallbackDepth, CONFIG.FallbackTimeMs)
        end
        if not mv then
            warnMsg("Yasal hamle bulunamadi (mat/pat olabilir). FEN: " .. fen)
            return
        end
        bestMove, bestUci = mv, moveToUci(mv)
        note = (mode == "Aggressive") and "dahili agresif motor (Patricia tarzi, Luau)" or "dahili Luau motoru (kopru kapali)"
        depthTxt = tostring(d)
        if mode == "Aggressive" and agg then
            scoreTxt = string.format("cp %s (agresiflik %d)", sc and tostring(sc) or "?", agg)
        else
            scoreTxt = sc and string.format("cp %d", sc) or "?"
        end
    end

    local sanTxt = "?"
    if bestMove then
        local okSan, san = pcall(toSan, st, bestMove)
        if okSan and san then sanTxt = san end
    end
    logMsg(string.format("En iyi hamle: %s (%s)", bestUci, sanTxt))
    logMsg(string.format("Motor: %s | Mod: %s | Derinlik: %s | Skor: %s (sira sahibine gore) | Tetik: %s",
        note, mode, depthTxt, scoreTxt, tostring(reason)))
    if CONFIG.DrawArrow then
        local aFrom, aTo = nil, nil
        if bestMove then
            aFrom, aTo = bestMove.f, bestMove.t
        elseif bestUci then
            aFrom = parseSq(bestUci:sub(1, 2))
            aTo = parseSq(bestUci:sub(3, 4))
        end
        if aFrom and aTo and aFrom ~= aTo and drawBestArrow(boardGui, aFrom, aTo) then
            logMsg("Ok cizildi: " .. sqName(aFrom) .. " -> " .. sqName(aTo))
        end
    end
    lastAnalyzedFen = fen
end

analyzeNow = function(reason)
    if inFlight then return false end
    task.spawn(function()
        inFlight = true
        local ok, err = pcall(doAnalyze, reason)
        if not ok then warnMsg("Analiz hatasi: " .. tostring(err)) end
        inFlight = false
    end)
    return true
end

--===========================================================================
-- Ana dongu: tahta degisimini izle + hotkey
--===========================================================================
local connections = {}
local function stopAll()
    running = false
    clearBestArrow()
    for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
    connections = {}
    if genv.RoChessStockfish then genv.RoChessStockfish = nil end
end

table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then return end
    if input.KeyCode == CONFIG.Hotkey then
        analyzeNow("sıcak tuş")
    end
end))

-- Acilista bir kez arka planda tara: ilk analiz Engine/BoardView onbellegini hazir bulsun
task.spawn(function()
    local ok = pcall(function() scanGameInstances(nil, true) end)
    if not ok then end
end)

-- Kopru yoklamasini baslat (loadstring-only mod aninda netlessin)
probeBridge()

task.spawn(function()
    local stablePlacement = nil
    local candidatePlacement = nil
    local candidateSince = 0
    while running do
        local ok = pcall(function()
            -- kopru kapaliyken periyodik yoklama (sonradan acilirsa otomatik yakalanir)
            if CONFIG.UseBridge and bridgeState == "down"
                and os.clock() - lastBridgeProbe >= CONFIG.BridgeProbeIntervalSec then
                probeBridge()
            end
            local boardGui = findBoardGui()
            if boardGui then
                local placement = uiPlacement(boardGui)
                if placement then
                    local now = os.clock()
                    if placement ~= candidatePlacement then
                        -- tas kayma animasyonu dahil her degisimde sayaci sifirla
                        candidatePlacement = placement
                        candidateSince = now
                    elseif placement ~= stablePlacement
                        and now - candidateSince >= CONFIG.PlacementStableSec then
                        local first = (stablePlacement == nil)
                        stablePlacement = placement
                        if not first then
                            assumedSide = (assumedSide == "w") and "b" or "w"
                        end
                        if CONFIG.AutoAnalyze and not inFlight then
                            local fen, _src, side, myColor, trusted = resolveFen(boardGui)
                            if fen and fen ~= lastAnalyzedFen then
                                if not trusted then
                                    warnThrottled("sideUntrusted",
                                        "Engine FEN'i henuz bulunamadi; sira tahmini guvenilir olmadigi icin otomatik analiz atlandi (RightShift ile manuel yapabilirsin).", 30)
                                elseif not CONFIG.AutoOnlyMyTurn or not myColor or side == myColor then
                                    analyzeNow(first and "otomatik (açılış)" or "otomatik")
                                end
                            end
                        end
                    end
                end
            end
        end)
        if not ok then
            -- tahta henuz yoksa sessizce bekle
        end
        task.wait(CONFIG.PollInterval)
    end
end)

--===========================================================================
-- Disariya acik API (executor konsolundan: RoChessStockfish.analyze())
--===========================================================================
genv.RoChessStockfish = {
    stop = stopAll,
    analyze = function() return analyzeNow("manuel (RoChessStockfish.analyze)") end,
    version = "1.0.0",
    config = CONFIG,
    _test = {
        scanEngines = scanEngineCandidates,
        engineModuleType = function() return type(getEngineModule()) end,
        findEngineFen = findEngineFen,
        findBoardView = findBoardView,
        gameEngineAnalyse = gameEngineAnalyse,
        localBotAnalyse = localBotAnalyse,
        verifiedAggressiveFromFen = function(fen)
            local st = fenToState(fen)
            if not st then return nil end
            local g = gameEngineAnalyse(fen)
            if type(g) ~= "table" then return { gameBest = tostring(g) } end
            local pick = verifiedAggressivePick(st, g.uci, g.whiteScore)
            return {
                gameBest = g.uci, gameWhiteScore = g.whiteScore, gameDepth = g.depth,
                pick = pick and (pick.uci .. " ws=" .. tostring(pick.whiteScore) .. " agg=" .. tostring(pick.agg)) or nil,
            }
        end,
        drawBestArrow = drawBestArrow,
        clearBestArrow = clearBestArrow,
        perftFen = function(fen, d)
            local st = fenToState(fen)
            return st and perft(st, d) or nil
        end,
        legalUci = function(fen)
            local st = fenToState(fen)
            if not st then return nil end
            local out = {}
            for _, mv in ipairs(genLegal(st, false)) do table.insert(out, moveToUci(mv)) end
            table.sort(out)
            return out
        end,
        bestMoveFromFen = function(fen, depth, timeMs)
            local st = fenToState(fen)
            if not st then return nil end
            local mv, sc, d = rootSearch(st, depth or CONFIG.FallbackDepth, timeMs or CONFIG.FallbackTimeMs)
            if not mv then return nil end
            local okSan, san = pcall(toSan, st, mv)
            return { uci = moveToUci(mv), san = okSan and san or "?", score = sc, depth = d }
        end,
        bestAggressiveFromFen = function(fen, depth, timeMs)
            local st = fenToState(fen)
            if not st then return nil end
            local mv, sc, d, agg = rootSearchAggressive(st, depth or CONFIG.FallbackDepth, timeMs or CONFIG.FallbackTimeMs)
            if not mv then return nil end
            local okSan, san = pcall(toSan, st, mv)
            return { uci = moveToUci(mv), san = okSan and san or "?", score = sc, depth = d,
                     aggression = agg }
        end,
        aggressionOfUci = function(fen, uci)
            local st = fenToState(fen)
            if not st then return nil end
            local mv = parseUciMove(st, uci)
            return mv and aggressionScore(st, mv) or nil
        end,
    },
}

logMsg("Yuklendi. F9 konsoluna en iyi hamle yazilacak.")
logMsg("Sicak tus: RightShift | Otomatik analiz: " .. (CONFIG.AutoAnalyze and "acik" or "kapali") ..
       " | Mod: " .. currentBotMode() .. " | Kopru: " .. CONFIG.BridgeUrl)
