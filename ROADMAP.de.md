# Roadmap

**Deutsch** · [English](ROADMAP.md)

Geplante Entwicklung. Die Reihenfolge kann sich ändern. Wünsche und Fehler bitte als
[Issue](https://github.com/brummilab/Sweepr/issues) melden.

## Erledigt

- **Grundfunktionen:** `sw clean`, `sw uninstall`, `sw optimize`, `sw purge`, Disk-Explorer `sw analyze` und Systemmonitor
  `sw status`
- **Sicherheit:** geschützte System- und Profilordner, Whitelist, `--dry-run` für alles, was löscht, Papierkorb für
  in `sw analyze` gelöschte Dateien, Protokoll `operations.log` mit `sw history`
- **Portable Version** (läuft z. B. vom USB-Stick, Daten bleiben im Programmordner) und **Installation mit Komponentenauswahl**
- **Windows entschlacken** (`sw features`): geprüfte Liste vorinstallierter Apps und optionaler Features, mit
  `--restore` zum Zurückholen
- **PC einmal prüfen** (`sw check`): nur lesend, mit HTML-Bericht, ohne Installation
- Launcher `sw.exe`, Hinweis auf neue Versionen
- `sw analyze` und `sw status` schlanker; `sw analyze` zeigt OneDrive-Ordner, ohne dort zu löschen
- `sw clean` überarbeitet: `--system` räumt nur noch alte Windows-Fehlerberichte unter `ProgramData` (die Ziele unter `C:\Windows` hatten keine Wirkung), Exit-Code 1, wenn ein Abschnitt abbricht; Entwickler- und Programm-Caches überarbeitet: Werkzeug-Caches nur über den eigenen Befehl des Werkzeugs, temporäre Office- und Drive-Dateien nur, wenn alt und das Programm geschlossen ist, Spielaufnahmen nur aus den eigenen Ordnern der Aufnahmeprogramme
- `sw purge` überarbeitet: in Git-Repositorys nur ignorierte Artefakte, nie verfolgte Inhalte; virtuelle Umgebungen, Artefakte ohne Git und kürzlich geänderte Projekte nur nach eigener Wahl; neu `--list` (JSON bei Umleitung); ohne Konsole nur Auflistung
- Installation, `sw update` und `sw remove` überarbeitet: immer das neueste Release als ZIP mit Prüfsummenprüfung, ohne Git; nach einem fehlgeschlagenen oder unterbrochenen Update bleibt die bisherige Version; `sw remove --dry-run` zeigt, was wegfällt; ein Git-Klon wird nie gelöscht

## Als Nächstes

- **Erstes Release** für die neue Installation und `sw update`, mit fertigen `analyze`- und `status`-Programmen, damit beide wieder ohne Go laufen
- **Bekannte Fehler beheben:** Release-Workflow, Pfade mit Sonderzeichen, kleinere
  Fehler aus der letzten Prüfung
- **Kern überarbeiten:** Verlauf (`sw history`), Schutz- und Löschlogik, Protokoll und Befehlsaufruf neu aufbauen,
  jeweils zuerst mit Tests
- **Abnahme auf echten Windows-10- und -11-PCs** (Installation, Portable, `sw features`, `sw check`)

## Danach

- Befehle `clean`, `purge`, `optimize` und `uninstall` im überarbeiteten Kern
- Feinschliff für `sw features` und den `sw check`-Bericht, einheitliche Gesundheitsprüfung
- Alle Go- und PowerShell-Tests vollständig in der CI

## Später

- Installation über **winget** und **Scoop**
- Vorstellung auf Reddit
- **Desktop-App mit Fenster** (Rust mit egui) als zweiter Weg neben `sw`, gebaut nach denselben Verhaltensbeschreibungen und Tests wie die Kommandozeile. Zuerst wandern die Go-Teile (`sw.exe`, `status`, `analyze`): Ihr heutiges Verhalten wird aufgezeichnet, und die Rust-Fassung muss dieselben Antworten geben, bevor sie sie ersetzt
