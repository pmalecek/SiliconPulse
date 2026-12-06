# SiliconPulse

Nativní dashboard pro macOS (Apple Silicon), který živě zobrazuje a animuje činnost čipu:
jádra CPU, GPU, Neural Engine, operační paměť, disk, napájení, teplotu, hierarchii cache
a tok dat mezi komponentami.

## Funkce

**Přehled**
- vytížení a frekvence každého jádra CPU (P/E clustery)
- hierarchie cache L1 → L2 → SLC → paměť s živým tokem dat a úspěšností SLC
- GPU: vytížení, frekvence, příkon, paměť
- Neural Engine: aktivita odhadnutá z datového toku do paměti
- operační paměť (aplikace, wired, komprimovaná, cache, swap, memory pressure)
- disk: obsazenost, rychlost čtení/zápisu
- příkon systému, SoC a GPU, teplota čipu
- odznak čipu podle modelu (M1–M4, Pro/Max/Ultra)

**Tok dat**
- mapa komponent propojených přes fabric + SLC se sdílenou pamětí
- animované trasy (čtení/zápis) podle naměřeného toku a vytížení

## Zdroje dat

Aplikace nepotřebuje práva administrátora. Používá:
- Mach API (`host_processor_info`, `host_statistics64`) a `sysctl`
- IOKit (GPU statistiky, blokové zařízení, frekvenční tabulky `pmgr`)
- neveřejnou knihovnu IOReport (stavy výkonu, čítače paměťového řadiče, energie GPU)
- SMC (příkon a teploty)

Kvůli neveřejným API aplikace nemůže být v App Store. Testováno na Apple M4 / macOS 27.

## Sestavení

Stačí Command Line Tools (Xcode není potřeba):

```sh
./build.sh       # sestaví build/SiliconPulse.app
./make_dmg.sh    # sestaví aplikaci a instalátor build/SiliconPulse.dmg
```

Ikona se generuje skriptem `tools/make_icon.swift` do `Resources/icon-1024.png`.

## Omezení

- Vytížení jednotlivých jader GPU a ANE macOS nezveřejňuje; mřížky jader ukazují celkovou hodnotu.
- Aktivita Neural Engine je odhad z datového toku (100 % ≈ 8 GB/s).
- Zaplnění a úspěšnost L1/L2 nelze bez práv roota změřit; velikost SLC je odhad z veřejných analýz.
- Aplikace je podepsaná jen ad-hoc; na jiném Macu je při prvním spuštění potřeba zvolit Otevřít z kontextové nabídky.
