# RoChess! x Stockfish 19 (rofish)

RoChess! tahtasındaki anlık konumu analiz edip **en iyi hamleyi** F9 konsoluna
**ve tahtada plan okuyla** gösteren loadstring scripti.

Hamle her zaman oyunun kendi **Vortex sunucu motoru** (analiz tahtasının motoru)
ile bulunur — ekstra kurulum gerekmez. Köprü açıksa Stockfish 19 da kullanılabilir;
ikisi de yoksa dahili Luau motoru devreye girer.

## Çalıştır (loadstring)

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Lexindd/rofish/main/main.lua"))()

-- Otomatik oynama (isteğe bağlı; her analizde yeniden okunur,
-- istersen oturum ortasında değiştir):
ROFISH_AUTO_PLAY = true   -- true: sıra gelince en iyi hamleyi otomatik oyna
                          -- bu satırı silersen varsayılan kapalı (false)
```

Executor'ında `game:HttpGet` çalışmazsa:

```lua
loadstring(httpget("https://raw.githubusercontent.com/Lexindd/rofish/main/main.lua"))()
```

Çalıştırdığında script tahtayı okur, sırası gelen taraf için en iyi hamleyi
hesaplar ve F9'a yazar:

```
[RoChess x Stockfish] FEN (oyun Engine.getFen()): rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1
[RoChess x Stockfish] En iyi hamle: e7e5 (e5)
[RoChess x Stockfish] Motor: oyun Vortex motoru | Derinlik: 20 | Skor: cp 41 (sıra sahibine göre) | Tetik: otomatik
[RoChess x Stockfish] Ok cizildi: e7 -> e5
```

En iyi hamle ayrıca tahtada, sağ tıklayıp sürükleyerek çizdiğin **plan okuyla**
(oyunun kendi `BoardView` oku) gösterilir; yeni hamle yapıldığında oyun oku
kendiliğinden temizler.

- Sıra **sizdeyken** hamle yapıldığında otomatik analiz eder.
- **`ROFISH_AUTO_PLAY = true`** ise hesaplanan en iyi hamle sıra sizdeyken
  otomatik **oynanır** (oyunun kendi akışıyla: online'da `App.playMove`,
  bot maçlarında `App.onBoardMove`). Varsayılan kapalıdır; açarsan bot senin
  yerine oynar ve oyun sunucusu bunu loglayabilir.
- **`RightShift`**: sıra kimde olursa olsun o anki konum için anında analiz.
- Durdurmak için scripti yeniden çalıştır ya da:
  ```lua
  RoChessStockfish.stop()
  ```

> **Not:** Loadstring tek başına yeterlidir — ekstra bir şey yapmana gerek yok.
> Best hamle, oyunun analiz tahtasındaki **Vortex sunucu motorundan** gelir
> (oyun sunucusu hesaplar; köprü gerekmez). Köprü yoksa da hata spam'i çıkmaz:
> script köprüyü açılışta yoklar, yoksa oyun motoruna/dahili motora geçer.
> Köprüyü sonradan açarsan 30 sn içinde otomatik yakalanır.
> **Stockfish 19** için aşağıdaki köprüyü de başlatabilirsin.

## Motorlar ve öncelik

1. **Oyun Vortex motoru** (`VortexBot.analyse` — sunucu tarafında hesaplar,
   genelde ~1 sn'de derinlik 18-20, sunucu cevap vermezse oyunun yerel
   `Bot` motoruna düşer)
2. **Köprü / Stockfish 19** (yerel köprü açıksa)
3. **Dahili Luau motoru** (alpha-beta + quiescence, son çare)

## Tam güç için: Stockfish köprüsü (opsiyonel)

Roblox Lua `.exe` çalıştıramadığı için Stockfish bu yerel köprüyle çağrılır:

```
RoChess! (loadstring: main.lua)        Bilgisayarın (localhost)
┌─────────────────────────┐ HTTP POST  ┌───────────────────────┐  UCI  ┌─────────────┐
│ tahtayı FEN'e çevirir,   │ ─────────▶ │ bridge/               │ ────▶ │ Stockfish 19│
│ sonucu F9'a yazar        │  /bestmove │ stockfish_bridge.py   │ ◀──── │ (.exe)      │
└─────────────────────────┘            └───────────────────────┘ best- └─────────────┘
                                        http://127.0.0.1:8765         move
```

Repo kökünden:

```powershell
# 1) Stockfish exe yoksa bir kez indir (~103 MB, repoda tutulmaz)
powershell -ExecutionPolicy Bypass -File .\bridge\download_stockfish.ps1

# 2) Köprüyü başlat (oyun açıkken çalışır durumda olmalı)
python bridge\stockfish_bridge.py
```

veya `bridge\start_bridge.bat` dosyasına çift tıkla. Şunu görmelisin:

```
stockfish bulundu: ...\stockfish\stockfish-windows-x86-64-universal.exe
Motor (stockfish): Stockfish 19
Köprü hazır: http://127.0.0.1:8765/bestmove
```

Köprü sadece `127.0.0.1` dinler; dışarıya açılmaz.

### FEN nasıl üretiliyor?

- **Birincil:** Oyunun kendi `ReplicatedStorage.Chess.Engine` örneği GC'de
  bulunup `:getFen()` çağrılır → sıra, rok, en-passant, yarım hamle sayacına
  kadar birebir doğru FEN. Taş seti (kozmetik) ve tahta yönünden
  (beyaz/siyah bakış) bağımsızdır.
- **Yedek:** `Board.Pieces` görselleri okunur; görsel→taş eşlemesi
  `Config.PIECE_IMAGES`'ten runtime'da kurulur (atlas setlerinde
  `Sprites.rect` kullanılır). Yön, `Board.Coords` yazılarından çıkarılır.

## Repo hiyerarşisi

```
rofish/
├── main.lua                  ← loadstring girişi (tek dosya, her şey içinde)
├── README.md                 ← bu dosya
├── .gitignore                ← exe / Stockfish klasörleri dışarıda
└── bridge/
    ├── stockfish_bridge.py   ← localhost HTTP ↔ UCI köprüsü (salt stdlib)
    ├── download_stockfish.ps1← Stockfish 19 exe indirir (resmi release)
    └── start_bridge.bat      ← köprüyü çift tıklamayla başlatır
stockfish/                    ← indirilen exe buraya gelir (gitignore'lu)
```

## Ayarlar (`main.lua` başındaki `CONFIG`)

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `UseGameEngine` | `true` | Oyunun Vortex sunucu motorunu (`VortexBot.analyse`) birincil yol olarak kullan |
| `GameEngineSeconds` | `1.0` | Oyun motoru zaman bütçesi (sn); sunucu genelde ~1 sn'de depth 18-20 döner |
| `GameEngineRetryDepthThreshold` | `12` | Sonuç bu derinliğin altındaysa (yerel motora düşmüş olabilir) sunucu bir kez daha denenir |
| `GameEngineRetryWaitSec` | `1.2` | Retry öncesi bekleme (sn); sunucu hız sınırına takılmamak için |
| `BridgeUrl` | `http://127.0.0.1:8765/bestmove` | Köprü adresi |
| `BridgeProbeIntervalSec` | `30` | Köprü kapalıyken yeniden yoklama aralığı (sn); kapalıyken analizler beklemeden oyun/dahili motora düşer |
| `UseBridge` | `true` | `false` = köprüyü hiç kullanma (hep oyun/dahili motor) |
| `MovetimeMs` | `300` | Stockfish düşünme süresi (ms) |
| `Depth` | `nil` | Verilirse süre yerine derinlik |
| `SkillLevel` | `nil` | 0–20, `nil` = tam güç |
| `AutoPlay` | `false` | `true`: sıra sizdeyken en iyi hamleyi otomatik oyna; loadstring altındaki `ROFISH_AUTO_PLAY` bunu ezer (her analizde okunur) |
| `AutoAnalyze` | `true` | Tahta değişince otomatik analiz |
| `AutoOnlyMyTurn` | `true` | Otomatik analiz sadece benim sıramda |
| `PollInterval` | `0.2` | Tahta yoklama aralığı (sn) |
| `PlacementStableSec` | `0.2` | Konum bu süre sabit kalınca analiz tetiklenir (taş kayma animasyonu elenir) |
| `Hotkey` | `RightShift` | Manuel analiz tuşu |
| `DrawArrow` | `true` | En iyi hamleyi tahtada sağ-tık oku olarak çiz |
| `ArrowColor` | `nil` | Ok rengi; `nil` = oyun teması (turuncu) |
| `ArrowAlpha` | `nil` | Ok opaklığı; `nil` = oyun varsayılanı (0.2) |
| `FallbackDepth` / `FallbackTimeMs` | `4` / `1000` | Dahili motor limiti |

Köprüyü de argümanla ayarlayabilirsin:
`python bridge\stockfish_bridge.py --port 8765 --movetime 300 --stockfish <yol>`

## Sorun giderme

- **Köprü yok / `Failed to connect to 127.0.0.1`** → Köprü çalışmıyor demektir.
  Bu bir hata değildir: script açılışta bir kez yoklar, yoksa sessizce oyun
  motoruna/dahili motora geçer ("loadstring-only" modu, F9'da bir kez yazar).
  Stockfish gücü için köprüyü başlat: `python bridge\stockfish_bridge.py`
- **F9'da bir şey görünmüyor** → Çıktılar `print`/`warn` ile yazılır;
  executor'ının "RedirectOutput" ayarı açık olmalı (Madium'da varsayılan açık).
- **`Tahta bulunamadı (ChessUI.Root.Board)`** → RoChess! masasında değilsin.
- **Köprü: `Stockfish exe bulunamadı`** → `.\bridge\download_stockfish.ps1`
  çalıştır ya da yolu `--stockfish` ile ver.

## GitHub / dağıtım notu

Bu repo **loadstring ile dağıtım** için tasarlandı: kullanıcıların tek yapması
gereken yukarıdaki tek satırlık loadstring. Stockfish exe'si (~103 MB)
repoya konmaz (`.gitignore`'da); köprü kullananlar `download_stockfish.ps1`
ile resmi release'ten indirir. Oyun motorunun çağrıları oyunun kendi
sunucusuna gider (analiz remote'u) ve sunucuda loglanabilir.

## Köprü API'si (test için)

```powershell
Invoke-RestMethod http://127.0.0.1:8765/health
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:8765/bestmove `
  -ContentType application/json `
  -Body '{"fen":"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1","movetime":300}'
# -> { ok:true, bestmove:"e2e4", ponder:"e7e5", depth:.., score:"cp ..", engine:"Stockfish 19", fen:"..." }
```
