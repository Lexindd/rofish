# RoChess! x Stockfish 19 x Patricia (rofish)

RoChess! tahtasındaki anlık konumu analiz edip hamleyi F9 konsoluna **ve
tahtada plan okuyla** gösteren loadstring scripti. İki bot modu var:

- **`"Best"`** → önce **oyunun kendi Vortex sunucu motoru** (analiz tahtasının motoru;
  loadstring-only, ekstra kurulum yok, derinlik ~18-20), olmazsa köprüden Stockfish 19,
  o da yoksa dahili Luau motoru
- **`"Aggressive"`** → önce Patricia (köprü varsa); yoksa **oyun motoruyla
  doğrulanan agresif hamle** (aday hamle oyunun yerel `Bot` motoruyla puan
  kaybı sınırında doğrulanırsa oynanır, doğrulanamazsa oyun motorunun en iyi
  hamlesi); oyun motoru da yoksa dahili agresif mod

## Çalıştır (loadstring)

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Lexindd/rofish/main/main.lua"))()

-- Bot modu (loadstring'in altındaki değişken; her analizde yeniden okunur,
-- oturum ortasında değerini değiştirmen yeterli):
ROFISH_BOT_MODE = "Best"        -- oyun Vortex motoru: en iyi hamle
-- ROFISH_BOT_MODE = "Aggressive" -- Patricia: en agresif hamle
```

Modlar: `"Best"` (varsayılan) ve `"Aggressive"` (`"Patricia"` da yazılabilir).
`Best` modu oyun sunucusunun Vortex motorunu kullanır — köprüye/exe'ye gerek yok.
Patricia exe'si yoksa/köprü kapalıysa `Aggressive` modu oyun motoruyla doğrulanan
agresif hamleyi, o da olmazsa oyun motorunun en iyi hamlesini gösterir;
dahili Luau motoru son çare olarak devreye girer.

Executor'ında `game:HttpGet` çalışmazsa:

```lua
loadstring(httpget("https://raw.githubusercontent.com/Lexindd/rofish/main/main.lua"))()
```

Çalıştırdığında script tahtayı okur, sırası gelen taraf için en iyi hamleyi
hesaplar ve F9'a yazar:

```
[RoChess x Stockfish] FEN (oyun Engine.getFen()): rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1
[RoChess x Stockfish] En iyi hamle: e7e5 (e5)
[RoChess x Stockfish] Motor: oyun Vortex motoru | Mod: Best | Derinlik: 20 | Skor: cp 41 (sıra sahibine göre) | Tetik: otomatik
[RoChess x Stockfish] Ok cizildi: e7 -> e5
```

En iyi hamle ayrıca tahtada, sağ tıklayıp sürükleyerek çizdiğin **plan okuyla**
(oyunun kendi `BoardView` oku) gösterilir; yeni hamle yapıldığında oyun oku
kendiliğinden temizler.

- Sıra **sizdeyken** hamle yapıldığında otomatik analiz eder.
- **`RightShift`**: sıra kimde olursa olsun o anki konum için anında analiz.
- Durdurmak için scripti yeniden çalıştır ya da:
  ```lua
  RoChessStockfish.stop()
  ```

> **Not:** Loadstring tek başına yeterlidir — ekstra bir şey yapmana gerek yok.
> `Best` modu, oyunun analiz tahtasındaki **Vortex sunucu motorunu** kullanır
> (oyun sunucusu hesaplar; köprü gerekmez). Köprü yoksa da hata spam'i çıkmaz:
> script köprüyü açılışta yoklar, yoksa oyun motoruna/dahili motora geçer.
> Köprüyü sonradan açarsan 30 sn içinde otomatik yakalanır.
> **Stockfish 19 / Patricia 5.1** için aşağıdaki köprüyü de başlatabilirsin.

## Tam güç için: motor köprüsü (opsiyonel)

Roblox Lua `.exe` çalıştıramadığı için motorlar bu yerel köprüyle çağrılır
(köprü her iki motoru da destekler; hangi motorun kullanılacağını istekteki
`engine` alanı belirler — script bunu `ROFISH_BOT_MODE`'a göre gönderir):

```
RoChess! (loadstring: main.lua)        Bilgisayarın (localhost)
┌─────────────────────────┐ HTTP POST  ┌───────────────────────┐  UCI  ┌─────────────┐
│ tahtayı FEN'e çevirir,   │ ─────────▶ │ bridge/               │ ────▶ │ Stockfish / │
│ sonucu F9'a yazar        │  /bestmove │ stockfish_bridge.py   │ ◀──── │ Patricia    │
└─────────────────────────┘            └───────────────────────┘ best- └─────────────┘
                                        http://127.0.0.1:8765         move
```

Repo kökünden:

```powershell
# 1) Motor exe'leri yoksa bir kez indir (repoda tutulmaz)
powershell -ExecutionPolicy Bypass -File .\bridge\download_stockfish.ps1   # Stockfish 19 (~103 MB) -> Best modu
powershell -ExecutionPolicy Bypass -File .\bridge\download_patricia.ps1    # Patricia 5.1 (~5 MB, AVX2) -> Aggressive modu

# 2) Köprüyü başlat (oyun açıkken çalışır durumda olmalı)
python bridge\stockfish_bridge.py
```

veya `bridge\start_bridge.bat` dosyasına çift tıkla. Şunu görmelisin:

```
stockfish bulundu: ...\stockfish-windows-x86-64-universal\stockfish\stockfish-windows-x86-64-universal.exe
Motor (stockfish): Stockfish 19
patricia bulundu: ...\patricia\patricia.exe
Motor (patricia): Patricia 5.1
Köprü hazır: http://127.0.0.1:8765/bestmove
```

Patricia'nın v3 (AVX2) sürümü çalışmazsa `.\bridge\download_patricia.ps1 -Variant v2` dene.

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
    ├── stockfish_bridge.py   ← localhost HTTP ↔ UCI köprüsü (Stockfish + Patricia, salt stdlib)
    ├── download_stockfish.ps1← Stockfish 19 exe indirir (resmi release)
    ├── download_patricia.ps1 ← Patricia 5.1 exe indirir (resmi release, AVX2/v2)
    └── start_bridge.bat      ← köprüyü çift tıklamayla başlatır
stockfish/                    ← Stockfish exe buraya gelir (gitignore'lu)
patricia/                     ← Patricia exe buraya gelir (gitignore'lu)
```

## Ayarlar (`main.lua` başındaki `CONFIG`)

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `BotMode` | `"Best"` | `"Best"` (oyun Vortex motoru) \| `"Aggressive"` (Patricia); loadstring altındaki `ROFISH_BOT_MODE` bunu ezer |
| `UseGameEngine` | `true` | `Best` modunda oyunun Vortex sunucu motorunu (`VortexBot.analyse`) birincil yol olarak kullan |
| `GameEngineSeconds` | `0.5` | Oyun motoru zaman bütçesi (sn); sunucu genelde ~1 sn'de depth 18-20 döner |
| `BridgeUrl` | `http://127.0.0.1:8765/bestmove` | Köprü adresi |
| `BridgeProbeIntervalSec` | `30` | Köprü kapalıyken yeniden yoklama aralığı (sn); kapalıyken analizler beklemeden dahili motora düşer |
| `UseBridge` | `true` | `false` = hep dahili Luau motoru |
| `MovetimeMs` | `300` | Motor düşünme süresi (ms) |
| `Depth` | `nil` | Verilirse süre yerine derinlik |
| `SkillLevel` | `nil` | 0–20, `nil` = tam güç |
| `AutoAnalyze` | `true` | Tahta değişince otomatik analiz |
| `AutoOnlyMyTurn` | `true` | Otomatik analiz sadece benim sıramda |
| `PollInterval` | `0.2` | Tahta yoklama aralığı (sn) |
| `PlacementStableSec` | `0.2` | Konum bu süre sabit kalınca analiz tetiklenir (taş kayma animasyonu elenir) |
| `Hotkey` | `RightShift` | Manuel analiz tuşu |
| `DrawArrow` | `true` | En iyi hamleyi tahtada sağ-tık oku olarak çiz |
| `ArrowColor` | `nil` | Ok rengi; `nil` = oyun teması (turuncu) |
| `ArrowAlpha` | `nil` | Ok opaklığı; `nil` = oyun varsayılanı (0.2) |
| `FallbackDepth` / `FallbackTimeMs` | `4` / `1000` | Dahili motor limiti |
| `AggressiveWindowCp` | `150` | Dahili agresif modda en iyi skorun bu kadar yakınındaki hamleler arasından seçim |
| `AggressiveVerifyWindowCp` | `100` | Oyun motoruyla doğrulamada izin verilen puan kaybı (cp, beyaz açısından) |

Köprüyü de argümanla ayarlayabilirsin:
`python bridge\stockfish_bridge.py --port 8765 --movetime 300 --stockfish <yol>`

## Sorun giderme

- **Köprü yok / `Failed to connect to 127.0.0.1`** → Köprü çalışmıyor demektir.
  Bu bir hata değildir: script açılışta bir kez yoklar, yoksa sessizce dahili
  Luau motoruyla devam eder ("loadstring-only" modu, F9'da bir kez yazar).
  Stockfish/Patricia gücü için köprüyü başlat: `python bridge\stockfish_bridge.py`
- **F9'da bir şey görünmüyor** → Çıktılar `print`/`warn` ile yazılır;
  executor'ının "RedirectOutput" ayarı açık olmalı (Madium'da varsayılan açık).
- **`Tahta bulunamadı (ChessUI.Root.Board)`** → RoChess! masasında değilsin.
- **Köprü: `Stockfish exe bulunamadı`** → `.\bridge\download_stockfish.ps1`
  çalıştır ya da yolu `--stockfish` ile ver.
- **`Patricia/kopruye ulasilamadi` / `engine bulunamadi: patricia`** →
  Patricia exe'si yok ya da köprü kapalı; `.\bridge\download_patricia.ps1`
  çalıştırıp köprüyü başlat. Bu sırada oyun motoruyla doğrulanan agresif hamle
  (veya oyun motorunun en iyi hamlesi) devreye girer.

## GitHub / dağıtım notu

Bu repo **loadstring ile dağıtım** için tasarlandı: kullanıcıların tek yapması
gereken yukarıdaki tek satırlık loadstring. Stockfish exe'si (~103 MB)
repoya konmaz (`.gitignore`'da); köprü kullananlar `download_stockfish.ps1` /
`download_patricia.ps1` ile resmi release'lerden indirir. Patricia, Adam Kulju'nun
MIT lisanslı motorudur: https://github.com/Adam-Kulju/Patricia (bu repo bir
bağlayıcıdır, motor kodu içermez).

## Köprü API'si (test için)

```powershell
Invoke-RestMethod http://127.0.0.1:8765/health
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:8765/bestmove `
  -ContentType application/json `
  -Body '{"fen":"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1","movetime":500}'
# -> { ok:true, bestmove:"e2e4", ponder:"e7e5", depth:.., score:"cp ..", engine:"Stockfish 19", fen:"..." }
```
