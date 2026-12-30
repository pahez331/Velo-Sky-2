# Velo Sky

Wetter-App für iOS (SwiftUI, iOS 17+) – genau für deinen Ort, nur mit Daten des Deutschen Wetterdienstes.

- **Wetter:** Kacheln (Temperatur, Zustand, Böen, Luftdruck, Mini-Radar mit Stationswerten und Warnung), Kurzfrist-Regen aus dem DWD-Radar, KI-Einschätzung mit Ampel, Stündlich-Balken, Matrixvorhersage (Tage × Stunden)
- **Karten:** DWD-Radar animiert von −1 h bis +2 h, Satellitenwolken (EUMETSAT)
- **Warnungen:** amtliche DWD-Warnungen
- **Widget:** Matrix (mittel: 3 Tage, groß: 8 Tage), Anzeige wählbar

Daten: DWD MOSMIX, Stationsmessungen, Radar und Warnungen über Bright Sky (CC BY 4.0, ohne Konto). Tag 11–15 als Trend: ECMWF HRES (Open-Meteo).

Build: Codemagic baut bei jedem Push auf `main` eine unsignierte IPA → GitHub-Release → mit ArcticSign signieren.
Fester Link: `https://github.com/pahez331/Velo-Sky-2/releases/latest/download/VeloSky.ipa`
