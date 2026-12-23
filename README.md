<p align="center"><img src="docs/ikona.png" width="112" alt="Ikona aplikace Záběr"></p>
<h1 align="center">Záběr</h1>
<p align="center">Snímky a nahrávky obrazovky pro Mac. Nahrávka se sama přiblíží tam, kam kliknete.</p>
<p align="center"><a href="https://github.com/hrabafh-debug/zaber/releases/latest"><b>Stáhnout zdarma</b></a></p>

![Nahrávka se sama přibližuje na místo kliknutí](docs/priblizeni.gif)

Celé video: [na šířku](video/Zaber-video.mp4), [na výšku](video/Zaber-video-instagram.mp4)

## Co umí

**Nahrávání.** Nahraje část obrazovky, okno nebo celou obrazovku i se zvukem Macu. Podle kliknutí navrhne přiblížení, plynule mezi nimi přejíždí a doplní zvuk kliknutí. Všechno jde potom upravit na časové ose. Uloží MP4 nebo GIF.

**Snímky.** Vyfotí výřez, okno, obrazovku i dlouhou stránku s posouváním. V editoru jsou šipky, text, čísla kroků, zvýraznění, rozostření, ořez a barevná pozadí. Snímek jde přiblížit gestem, tlačítky nebo ⌘+ a ⌘−.

**Web.** Zadáte adresu a stránka se vyfotí celá, v šířce počítače, tabletu nebo telefonu.

**Knihovna.** Všechno je na jednom místě a hledá se i podle textu na snímku.

**Sdílení v místní síti.** Odkaz platí hodinu, den nebo týden a jde kdykoli zrušit.

| | |
|---|---|
| ![Nový záběr](docs/novy-zaber.png) | ![Nahrávání](docs/nahravani.png) |
| ![Úprava videa](docs/video.png) | ![Úprava snímku](docs/editor.png) |
| ![Knihovna](docs/knihovna.png) | ![Web](docs/web.png) |

Obsah na obrázcích i ve videích je smyšlený.

## Instalace

Potřebujete macOS 15 nebo novější a Mac s čipem Apple (M1 a novější).

1. Stáhněte `Zaber-0.1.dmg` z [poslední verze](https://github.com/hrabafh-debug/zaber/releases/latest), otevřete ho a přetáhněte Záběr do složky Aplikace.
2. Při prvním spuštění macOS aplikaci zablokuje, protože není ověřená společností Apple. Hlášku zavřete.
3. Otevřete **Nastavení systému → Soukromí a zabezpečení**, sjeďte dolů a u Záběru zvolte **Přesto otevřít**.
4. Povolte aplikaci záznam obrazovky a spusťte ji znovu.

Neověřenou aplikaci otevírejte jen tehdy, když jejímu původu věříte. Celý zdrojový kód je tady a aplikaci si z něj můžete sestavit sami.

## Zkratky

| Zkratka | Akce |
|---|---|
| ⌃⌥1 | Část obrazovky |
| ⌃⌥2 | Okno |
| ⌃⌥3 | Celá obrazovka |
| ⌃⌥4 | Dlouhá stránka |
| ⌃⌥5 | Spustit a ukončit nahrávání |

V Nastavení jdou změnit.

## Soukromí

Snímky a nahrávky zůstávají ve vašem Macu. Aplikace nemá účty, reklamy ani měření. K síti se připojí jen tehdy, když fotíte web nebo vytvoříte odkaz ke sdílení. Sdílený odkaz funguje jen v místní síti a přenos není šifrovaný, proto ho nepoužívejte na veřejné Wi‑Fi.

## Co ještě není vyzkoušené

Verze 0.1 je první vydání. Zatím nejsou vyzkoušené: mikrofon a kamera, více monitorů, otevření sdíleného odkazu z jiného zařízení a popisky od Apple Intelligence. Chybu můžete nahlásit v [Issues](https://github.com/hrabafh-debug/zaber/issues).

## Sestavení ze zdrojů

Potřebujete Xcode se Swiftem 6.2. Aplikace nemá žádné závislosti třetích stran.

```bash
swift test
```

```bash
scripts/build-app.sh
```

Hotová aplikace je v `build/Zaber.app`. Logika a vykreslování jsou v `Sources/ZaberCore`, okna a ovládání v `Sources/Zaber`. Prostorové objekty kreslí `scripts/render-art.swift`.

## Licence

Aplikaci smíte zdarma používat, zdrojový kód je zveřejněný k nahlédnutí. Podrobnosti jsou v souboru [LICENSE](LICENSE).
