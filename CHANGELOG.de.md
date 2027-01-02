# Änderungsliste

Was sich für Benutzer von Sweepr ändert, neueste Version zuerst.

## Unveröffentlicht

- Erstes Release: ein Kommandozeilenprogramm für Windows 10 und 11, das sich für den aktuellen Benutzer installiert, mit `sw update` aktualisiert wird und auch als portable Version erhältlich ist.
- `sw clean` löscht temporäre Dateien, Caches und Logs; `sw clean --dry-run` zeigt nur, was wegfiele.
- `sw uninstall` entfernt Programme mit deren eigenem Deinstallationsprogramm und nennt Installationsordner, die übrig bleiben.
- `sw features` entfernt vorinstallierte Apps und schaltet optionale Windows-Features ab; `sw features --restore` hilft, sie zurückzuholen.
- `sw check` sieht sich den PC einmal an und berichtet, was es findet, ohne etwas zu ändern.
- `sw optimize` prüft den Zustand des Systems und optimiert in einer Administrator-PowerShell das Systemlaufwerk.
- `sw analyze` zeigt, welche Ordner und Dateien Platz belegen, und kann sie in den Papierkorb verschieben.
- `sw status` zeigt Prozessor, Arbeitsspeicher, Datenträger, Netzwerk und die aktivsten Programme live.
- `sw purge` findet Build- und Paketordner alter Projekte und löscht die ausgewählten endgültig.
- `sw history` zeigt, was Sweepr entfernt hat.

### Wenn Sweepr schon installiert ist

- Einmal neu installieren: den alten Programmordner umbenennen (normalerweise `%LOCALAPPDATA%\Programs\sweepr-cli`), die [Installationszeile](https://github.com/brummilab/Sweepr/blob/main/README.de.md#eine-zeile-in-powershell) starten und eigene Dateien aus dem alten Ordner zurückkopieren.
