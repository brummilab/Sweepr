<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/img/logo-wordmark-dark.svg">
    <img src="docs/img/logo-wordmark-light.svg" alt="Sweepr" width="480">
  </picture>
  <p><b>Windows-PC aufräumen, Apps deinstallieren, optimieren, Speicher analysieren, System überwachen. Freies Open-Source-CLI.</b></p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL_v3-blue.svg?style=flat-square" alt="License"></a>
  <p><b>Deutsch</b> · <a href="README.md">English</a></p>
  <p><a href="https://brummilab.github.io/Sweepr/de/">Projektseite</a> · <a href="ROADMAP.de.md">Roadmap</a> · <a href="CHANGELOG.de.md">Änderungsliste</a></p>
</div>

## Funktionen

- **Deep Clean** (`sw clean`): Temp-Dateien, Caches, Logs und Browser-Reste entfernen
- **Deinstallieren** (`sw uninstall`): Apps mit ihrem eigenen Uninstaller entfernen und übrig gebliebene Installationsordner anzeigen
- **Optimieren** (`sw optimize`): Systemlaufwerk optimieren (braucht Administratorrechte und Netzstrom; nur bei gesunder Platte; ohne Konsole nur SSD-Trim), Systemabbild prüfen und auf Wunsch reparieren, Systemdateiprüfung auf Wunsch, Bericht mit den gefundenen Problemen; startet Windows nie neu
- **Speicheranalyse** (`sw analyze`): interaktiver Disk-Explorer (TUI), große Dateien finden
- **Live-Monitoring** (`sw status`): CPU, RAM, Disk, Netzwerk, Prozesse in Echtzeit
- **Projekt-Purge** (`sw purge`): alte Build-Artefakte (`node_modules`, `bin/obj`, …) entfernen
- **Windows entschlacken** (`sw features`): vorinstallierte Microsoft-Apps und optionale Windows-Features aus einer geprüften Liste entfernen bzw. abschalten

## Schnellstart

Sweepr läuft auf Windows 10 und 11 mit dem eingebauten Windows PowerShell 5.1. Die Release-Dateien liegen unter [github.com/brummilab/Sweepr/releases](https://github.com/brummilab/Sweepr/releases):

| Datei | Zweck |
| --- | --- |
| `sweepr-<version>-x64.zip` | Programmdateien mit `install.ps1` und den fertigen TUI-Tools; normale Installation. Die `sw.exe` darin ist für Paketmanager und wird nicht installiert |
| `sweepr-<version>-x64-portable.zip` | dasselbe plus Markierungsdatei `sweepr.portable`; Start mit `sw.exe`, läuft ohne Installation, siehe [Portable Version](#portable-version) |
| `analyze-windows-x64.exe`, `status-windows-x64.exe` | die beiden TUI-Tools einzeln; Sweepr lädt sie bei Bedarf selbst nach und prüft sie gegen `SHA256SUMS.txt` |
| `SHA256SUMS.txt` | SHA-256-Prüfsummen der beiden ZIPs und der beiden TUI-Tools |

Wege zu Sweepr:

### Eine Zeile in PowerShell

```powershell
irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1 | iex
```

Lädt das ZIP des neuesten Releases, prüft es gegen `SHA256SUMS.txt` und startet dessen `install.ps1`. Braucht weder Git noch Go. In einer normalen PowerShell ausführen, nicht als Administrator; Sweepr wird nur für den aktuellen Benutzer installiert. Ein erneuter Aufruf aktualisiert oder repariert die Installation.

Mit einem anderen Programmordner:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1))) -InstallDir D:\Tools\sweepr
```

Beim erneuten Ausführen denselben Ordner wieder angeben; ohne Angabe nimmt die Zeile den Standardordner. `sw update` findet seinen Ordner selbst.

Es gibt noch kein Release. Bis zum ersten meldet die Zeile oben nur das und installiert nichts; bis dahin hilft ein [Git-Klon](#git-klon).

### Release-ZIP

`sweepr-<version>-x64.zip` in einen eigenen Ordner entpacken, nicht in den Programmordner, und darin den Installer starten. Danach wird der entpackte Ordner nicht mehr gebraucht.

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

### Portables ZIP

Nichts installieren: Ordner entpacken und `sw.exe` starten, siehe [Portable Version](#portable-version).

### Git-Klon

Für die Entwicklung oder um den Code vorher zu lesen. `install.ps1` richtet den Klon dort ein, wo er liegt, und kopiert nichts:

```powershell
git clone https://github.com/brummilab/Sweepr.git
powershell -ExecutionPolicy Bypass -File .\Sweepr\install.ps1
```

Für `analyze.exe` und `status.exe` nutzt der Installer die Release-Dateien nur, wenn der Quellcode im Klon dem Release entspricht; sonst baut er sie mit **Go**. Zum Aktualisieren `git pull` und danach `install.ps1` erneut ausführen; `sw update` ändert in einem Klon nichts.

### Prüfsumme

```powershell
Get-FileHash .\sweepr-<version>-x64.zip -Algorithm SHA256   # mit SHA256SUMS.txt vergleichen
```

Die Prüfsumme zeigt, dass eine Datei vollständig ist und die aus dem Release ist. Sie ist keine Signatur: Sie kommt von derselben Stelle wie die Datei, und die Releases sind nicht code-signiert.

## Installation mit Komponentenauswahl

Das Programm kommt in den mit `-InstallDir` angegebenen Ordner. Ohne die Angabe richtet `install.ps1` den eigenen Ordner ein, wenn er ein Git-Klon oder eine Installation ist, und installiert sonst nach `%LOCALAPPDATA%\Programs\sweepr-cli`. Der Ordner muss leer sein oder eine Sweepr-Installation enthalten, auf einem lokalen Laufwerk liegen, einen Pfad von höchstens 100 Zeichen haben und darf nicht in Windows, Program Files, ProgramData oder `%LOCALAPPDATA%\Temp` liegen. Vier Komponenten sind wählbar; der Kern (Programmdateien, `sw.cmd`, `sweepr.cmd`) wird immer installiert:

| Komponente | Wirkung | Standard |
| --- | --- | --- |
| `path` | Programmordner in den Benutzer-PATH eintragen | an |
| `shortcut` | Startmenü-Eintrag „Sweepr CLI“ anlegen | aus |
| `analyze` | `analyze.exe` bei der Installation bereitstellen | an |
| `status` | `status.exe` bei der Installation bereitstellen | an |

Ein nicht gewähltes TUI-Tool wird beim ersten `sw analyze` bzw. `sw status` nachgeladen.

Bei einer neuen Installation entscheidet die erste zutreffende Regel:

1. `-Components path,shortcut,analyze,status`: genau diese Komponenten. Mit Leerzeichen getrennt braucht die Liste Anführungszeichen: `-Components "path status"`.
2. Umgebungsvariable `SWEEPR_COMPONENTS` (gleiches Format): genau diese Komponenten.
3. Echte Konsole und kein `-NoPrompt`: ein Menü mit dem Standard als Vorauswahl. Pfeil hoch/runter bewegt, Leertaste schaltet um, Enter installiert, Esc oder Q bricht ab (nichts wird installiert, Exit-Code 3).
4. Sonst der Standard.

Ein unbekannter Komponentenname bricht mit Exit-Code 2 ab, bevor etwas geändert wird.

```powershell
# Ohne Menü: nur PATH und das Status-Tool
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Components path,status -NoPrompt
```

Ist Sweepr schon installiert, erscheint kein Menü, und PATH-Eintrag, Verknüpfung und Tools bleiben, wie sie sind: Ein selbst entfernter PATH-Eintrag kommt nicht zurück. Mit `-Components` lässt sich später etwas hinzufügen.

## Aktualisieren und entfernen

**Aktualisieren:** `sw update` installiert das neueste Release. Es prüft den Download gegen `SHA256SUMS.txt`, lädt nichts, wenn Sweepr aktuell ist, und installiert nie eine ältere Version. Schlägt ein Update fehl, bleibt die bisherige Version; ein unterbrochenes Update wird beim nächsten Start von `sw` rückgängig gemacht. Selbst geänderte Programmdateien bleiben in einem Ordner `kept-<Datum>` im Programmordner erhalten. Die portable Version, ein Git-Klon und Pakete von winget oder Scoop werden nicht geändert; `sw update` nennt dafür den richtigen Weg.

**Entfernen:** `sw remove --dry-run` listet alles auf, was wegfällt und was bleibt, und ändert nichts. `sw remove` fragt mit `(y/N)` zuerst nach dem Programm und dann nach den Einstellungen; es braucht eine interaktive Konsole. Das bleibt:

- Dateien im Programmordner, die nicht von Sweepr stammen oder die man selbst geändert hat, und die Ordner `kept-<Datum>`
- das Protokoll `operations.log` und `features-removed.json`, das `sw features --restore` braucht; die übrigen Einstellungen, wenn man ihrem Entfernen nicht zustimmt
- der Ordner von `SWEEPR_DATA_DIR`
- der Ordner eines Git-Klons; dort nimmt `sw remove` nur PATH-Eintrag, Verknüpfung, Cache und nach Rückfrage die Einstellungen weg
- der Cache- oder der Einstellungsordner, wenn ein Git-Klon oder der Programmordner darin liegt

Eine Installation und ein Git-Klon desselben Benutzers teilen sich Einstellungen und Cache.

Installation, `sw update` und `sw remove` laufen nicht als Administrator. Die einzige Ausnahme ist ein PC ohne normale Sitzung, also mit abgeschalteter UAC oder dem eingebauten Administratorkonto.

**Einmal neu installieren:** Installationen, die vor dem ersten Release mit Git entstanden sind, lassen sich nicht mit `sw update` aktualisieren. Den alten Ordner (`%LOCALAPPDATA%\Programs\sweepr-cli`) umbenennen, zum Beispiel in `sweepr-cli-old`, die Zeile aus [Eine Zeile in PowerShell](#eine-zeile-in-powershell) ausführen und eigene Dateien zurückkopieren, falls es welche gibt. Danach den alten Ordner löschen. Einstellungen und Protokoll liegen im Profil und bleiben.

## Portable Version

Die portable Version braucht keine Installation. Sie legt ihre eigenen Dateien weder im Benutzerprofil ab noch ändert sie den PATH oder das Startmenü.

1. `sweepr-<version>-x64-portable.zip` aus den [Releases](https://github.com/brummilab/Sweepr/releases) in einen beschreibbaren Ordner entpacken (z. B. auf einen USB-Stick).
2. `sw.exe` in diesem Ordner starten (`.\sw.exe`, `.\sw.exe clean --dry-run`, …). Es startet `sweepr.ps1` aus demselben Ordner.

Erkannt wird der Portable-Modus an der Datei `sweepr.portable` neben `sweepr.ps1`. Alle Sweepr-eigenen Dateien liegen dann im Unterordner `data` des Programmordners: Einstellungen, Whitelist und das Protokoll `operations.log` in `data\config`, Zwischenspeicher (Update-Prüfung, App-Scan-Cache) in `data\cache`. Das Protokoll wandert also mit dem Ordner; `sw history` zeigt es an, `SWEEPR_NO_OPLOG=1` schaltet es ab. Die Update-Prüfung läuft wie sonst und weist auf neue Versionen hin.

- **Update:** `sw update` aktualisiert nichts, sondern nennt den Download (`sweepr-<version>-x64-portable.zip`) und beendet sich mit Exit-Code 1. Neues ZIP laden, die Programmdateien ersetzen und den Ordner `data` behalten.
- **Entfernen:** `sw remove` löscht nichts und beendet sich mit Exit-Code 1. Zum Entfernen den Ordner selbst löschen; die eigenen Daten liegen in `data`. `install.ps1 -Uninstall` verweigert einen portablen Ordner ebenfalls.
- **Nicht beschreibbarer Ort:** Kann Sweepr den Datenordner nicht anlegen oder beschreiben, endet es mit der Meldung `Sweepr data folder is not writable: <Pfad>. Sweepr does not fall back to your user profile.` und Exit-Code 1. Es weicht nie ins Benutzerprofil aus.
- **Anderer Datenordner:** Mit der Umgebungsvariable `SWEEPR_DATA_DIR` (auch ohne Portable-ZIP nutzbar) legt man den Datenordner selbst fest; siehe [Ordner](#ordner). Sie hat Vorrang vor `data`.

Die Bereinigungsziele von `sw clean` & Co. sind unabhängig davon weiterhin die Ordner des Windows-Profils; portabel sind nur Sweeprs eigene Daten.

## PC einmal prüfen (`sw check`)

Einen fremden PC nur ansehen, ohne etwas zu installieren oder zu ändern:

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; iwr -useb https://raw.githubusercontent.com/brummilab/Sweepr/main/check.ps1 | iex
```

`check.ps1` lädt das neueste portable Release in einen eigenen Ordner unter `%TEMP%`, prüft es gegen `SHA256SUMS.txt` (bei Abweichung läuft nichts), startet darin `sw check --report` (nur lesend, nichts wird gelöscht) und entfernt den Ordner danach wieder. Übrig bleibt nur der HTML-Bericht in `%TEMP%`. Im Constrained Language Mode oder wenn eine Gruppenrichtlinie die Ausführungsrichtlinie auf `Restricted` oder `AllSigned` setzt, bricht es vor dem Download mit einer Meldung ab. Braucht Sweepr 0.2 oder neuer.

## Befehle

```powershell
sw                           # Interaktives Menü
sw clean                     # Aufräumen
sw uninstall                 # Apps entfernen
sw optimize                  # System prüfen, Systemlaufwerk optimieren
sw analyze                   # Disk-Explorer
sw status                    # Live-Systemmonitor
sw purge                     # Projekt-Build-Artefakte entfernen
sw features                  # Vorinstallierte Apps / Windows-Features entfernen

sw update                    # Auf das neueste Release aktualisieren (portabel, Klon: nennt den Weg)
sw remove                    # Sweepr vom PC entfernen (portabel: löscht nichts)
sw --help                    # Hilfe
sw --version                 # Version
```

**Erst ansehen, dann löschen**

```powershell
sw clean --dry-run
sw uninstall --dry-run
sw optimize --dry-run
sw purge --dry-run
sw features --dry-run        # Zeigt die exakten Befehle, ändert nichts
sw remove --dry-run          # Listet, was wegfällt und was bleibt
sw features --list           # Nur auflisten (JSON, wenn umgeleitet)
sw features --restore        # Früher Entferntes wiederherstellen (mit --dry-run nur Vorschau)
sw history                   # Was wurde wann entfernt?
sw history --json

sw clean --dry-run --debug   # Vorschau + Detail-Log
sw clean --whitelist         # Geschützte Pfade verwalten
sw clean --system            # Zusätzlich alte Windows-Fehlerberichte unter ProgramData (Administrator-PowerShell)
sw clean --game-media        # Zusätzlich Spielaufnahmen älter als 90 Tage (Ordner der Aufnahmeprogramme)
sw purge --paths             # Projekt-Suchordner festlegen
sw purge --list              # Projekte und Artefakte nur auflisten (JSON bei Umleitung)
sw analyze D:\               # Anderes Laufwerk analysieren
sw uninstall --list          # Installierte Apps auflisten (JSON, wenn umgeleitet)
sw uninstall --rescan        # Alle App-Größen neu messen
sw analyze --json D:\        # Disk-Report als JSON
```

## Windows entschlacken (`sw features`)

`sw features` bietet nur Einträge aus einer **geprüften Liste** an (vorinstallierte Microsoft-Apps wie Wetter, News, Solitaire, Xbox-Apps sowie optionale Features wie PowerShell 2.0, XPS-Dienste, Internet Explorer 11, Windows Media Player). Was Windows zum Laufen braucht (Store, App Installer, Sicherheit, Edge, WebView2, Laufzeiten, Hyper-V, WSL, SMB, .NET), wird nie angeboten.

- Menü mit Pfeiltasten, Leertaste wählt, Enter bestätigt, Esc/Q bricht ab. **Nichts ist vorausgewählt**; vor dem Entfernen fragt Sweepr `(y/N)`.
- Apps werden für den aktuellen Benutzer entfernt (ohne Administrator). `--all-users-future` entfernt sie zusätzlich für künftige Benutzer (Administrator nötig).
- Optionale Features werden nur abgeschaltet (nicht gelöscht) und brauchen eine Administrator-PowerShell. Sweepr fordert keine Rechte an und startet nie neu; braucht Windows einen Neustart, steht am Ende „Restart Windows to finish.“
- Direkt vor dem Entfernen wird jeder Eintrag noch einmal geprüft; jede Aktion steht im Protokoll (`sw history`).
- Rückgängig mit `sw features --restore`: Vor jedem Entfernen speichert Sweepr einen Eintrag in `features-removed.json` im Datenordner (Profil, portabel oder `SWEEPR_DATA_DIR`). Lässt sich die Liste nicht lesen oder speichern, wird nichts entfernt; `sw remove` behält die Datei wie `operations.log`. `--restore` zeigt die gespeicherten Einträge im Menü (nichts vorausgewählt), `--restore --dry-run` zeigt die exakten Befehle, danach fragt Sweepr `(y/N)`.
  - Optionale Features: `Enable-WindowsOptionalFeature -Online -FeatureName <Name> -NoRestart` (Administrator-PowerShell nötig; ein Neustart wird nur gemeldet, nie ausgeführt).
  - Apps: `winget install --id <Store-ID> --source msstore`; ohne bekannte Store-ID oder ohne winget nennt Sweepr den Microsoft Store. Ist die App schon installiert, wird nur der Eintrag entfernt.
  - Erfolgreich Wiederhergestelltes verschwindet aus der Liste; Fehlgeschlagenes bleibt für einen neuen Versuch. `--restore` lässt sich nicht mit `--list` oder `--all-users-future` kombinieren.

## Sicherheit

Sweepr kann Dateien löschen, deshalb werden Pfade validiert und System- sowie Profilordner geschützt. `uninstall`, `purge` und `remove` fragen vor dem Entfernen nach. Was nicht nachweislich sicher ist, wird übersprungen.

- `clean`, `uninstall` und `purge` zuerst mit `--dry-run` ansehen, bei Bedarf `--debug` dazu
- `sw clean` leert die Caches von npm, pnpm, pip, Go und mise nur mit dem eigenen Aufräumbefehl des Werkzeugs, in dem Ordner, den das Werkzeug nennt; fehlt das Werkzeug oder ist seine Antwort unklar, bleibt der Cache. Temporäre Dateien von Office und Google Drive gehen nur, wenn sie älter als 7 Tage sind und das Programm nicht läuft
- `sw clean` endet mit Exit-Code 1, wenn ein Abschnitt an einem unerwarteten Fehler abbricht oder der Lauf nicht beginnen kann; ein einzelner übersprungener oder fehlgeschlagener Eintrag lässt den Exit-Code bei 0
- `sw purge` durchsucht die Projektordner (`Documents\GitHub`, `source\repos`, `Projects`, `Code`, `repos` und ähnliche unter dem Profil, `D:\Projects`, `D:\Code`, `D:\Development`; `sw purge --paths` ersetzt die Liste) nur auf lokalen Laufwerken. In einem Git-Repository bietet es nur Artefakte an, die die `.gitignore` des Repositorys oder `.git/info/exclude` ignoriert, nie verfolgte Inhalte; kann Git das nicht bestätigen, wird das Artefakt nicht angeboten und als „nicht geprüft“ gezählt. Virtuelle Umgebungen (`.venv`/`venv` mit `pyvenv.cfg`) sowie `build`, `dist`, `bin`, `obj`, `target` außerhalb eines Git-Repositorys sind gekennzeichnet und werden nur einzeln gewählt entfernt; Projekte mit Änderungen in den letzten 7 Tagen sind als „recent“ gekennzeichnet und von „alle auswählen“ ausgenommen. Ohne interaktive Konsole listet `sw purge` nur auf und endet mit Exit-Code 1
- `sw uninstall` startet den eigenen Uninstaller der App und meldet sie erst als entfernt, wenn Windows sie nicht mehr führt. Die Liste vor `Continue?` zeigt, ob ein Uninstaller still läuft oder ein Fenster öffnet. `--dry-run` zeigt das Menü und danach die exakten Befehle. Ohne interaktive Konsole wird nichts deinstalliert: Der Befehl listet die Apps auf und endet mit Exit-Code 1, ebenso wenn eine gewählte App nicht entfernt wurde
- `sw uninstall` löscht keine Ordner. Es nennt übrig gebliebene Installationsordner mit ihrer Größe; „shared or unclear“ heißt, dass noch etwas anderes den Ordner nutzen könnte. Vor dem Löschen auf eigene Dateien prüfen
- Store-Apps werden samt ihren Daten entfernt. In einer über UAC als Administrator gestarteten PowerShell sind Desktop-Apps, die nur für das eigene Benutzerkonto installiert sind, sichtbar, aber nicht wählbar
- `clean` und `purge` löschen endgültig; in `sw analyze` gelöschte Dateien gehen in den Papierkorb
- `sw analyze` zeigt OneDrive- und andere Cloud-Ordner, löscht dort aber nie; Dateien, die nur online liegen, zählen auf dem Datenträger mit 0 Byte und erscheinen als „online“. Links, geschützte Ordner und die Datenordner von Sweepr lassen sich dort ebenfalls nicht löschen. Die Whitelist liest `sw analyze` noch nicht
- Als normaler Benutzer ausführen; System-Schritte laufen nur in einer Administrator-PowerShell. Installation, `sw update` und `sw remove` laufen nicht als Administrator
- Pfade schützen mit `sw clean --whitelist`. Einträge dürfen in Anführungszeichen stehen (wie "Als Pfad kopieren"), `/` statt `\` enthalten sowie `%VAR%` und `~` (Profilordner) nutzen. Einträge mit `*` oder `?` schützen auch alle Unterordner. Die Datei wird als UTF-8 (mit BOM) geschrieben; Umlaute sind möglich. Für `purge_paths.txt` gelten dieselben Schreibweisen.
- Aktivitäten werden in `%USERPROFILE%\.config\sweepr\operations.log` protokolliert (portabel: `data\config\operations.log`; `sw history`; abschalten mit `SWEEPR_NO_OPLOG=1`)
- `C:\Windows`, `C:\Program Files`, Windows-Defender-Ordner und das Profil-Stammverzeichnis werden nie angefasst

Sicherheitslücken bitte privat über [GitHub Security Advisories](https://github.com/brummilab/Sweepr/security/advisories/new) melden, nicht als öffentliches Issue. Details: [SECURITY.de.md](SECURITY.de.md).

## Ordner

| | Installiert (Standard) | Portable | mit `SWEEPR_DATA_DIR=<Ordner>` |
| --- | --- | --- | --- |
| Befehl | `sw`, `sweepr` | `sw.exe` im Programmordner | wie die Installation |
| Programme (inkl. TUI-Tools in `bin\`) | `%LOCALAPPDATA%\Programs\sweepr-cli` | der entpackte Ordner | wie die Installation |
| Konfiguration und Protokoll | `%USERPROFILE%\.config\sweepr` | `<Programmordner>\data\config` | `<Ordner>\config` |
| Cache | `%USERPROFILE%\.cache\sweepr` | `<Programmordner>\data\cache` | `<Ordner>\cache` |
| Update-Quelle | neuestes Release von `brummilab/Sweepr` (Git-Klon: `git pull`) | neues ZIP aus den Releases | wie die Installation |

- **Konfiguration und Protokoll** enthalten Whitelist (`whitelist.txt`), `operations.log`, die Suchordner von `sw purge` (`purge_paths.txt`), die Liste des letzten `sw clean` (`clean-list.txt`), das Debug-Protokoll (`--debug`) und die Einstellungen von `sw status`.
- **Cache** enthält die gemessenen App-Größen von `sw uninstall` und die Daten der Update-Prüfung. Die TUI-Tools `analyze.exe` und `status.exe` liegen nicht hier, sondern im Programmordner unter `bin\`.
- **`SWEEPR_DATA_DIR`** gilt vor dem Portable-Modus und vor dem Profil. Ein relativer Pfad wird gegen das aktuelle Verzeichnis aufgelöst. Ist der Ordner nicht beschreibbar, bricht Sweepr ab, statt ins Profil auszuweichen. `sw remove` und `install.ps1 -Uninstall` entfernen nur die Installation, nennen den Datenordner und löschen ihn nie.
- Der aktive Daten- und Cache-Ordner steht automatisch unter dem Schutz der Whitelist, auch wenn er in einem Bereinigungsziel liegt.

Sweepr ist noch nicht über winget oder Scoop erhältlich. Die Releases sind nicht code-signiert.

## Entwicklung

```powershell
.\scripts\test.ps1                 # Pester- und Go-Tests
Invoke-Pester -Path .\tests        # Nur PowerShell-Tests
go test ./cmd/...                  # Nur Go-Tests
go build -o bin\analyze.exe .\cmd\analyze
go build -o bin\status.exe .\cmd\status
.\sweepr.ps1 clean --dry-run
```

Jeder Push und jeder Pull-Request auf `main` startet die GitHub-Actions-Workflows **Validation** (Pester unter PowerShell 5.1 und 7, Go-Tests, Windows-Builds) und **Check** auf `windows-latest`, dazu das Gate unter Linux.

Vor jedem Merge muss das Gate grün sein:

```bash
./scripts/gate.sh                  # gofmt, go vet/test, Windows-Build, PowerShell-Syntax, Pester
```

Unter Windows (Git Bash) laufen dabei alle Pester-Tests; sonst läuft die ganze Suite, und nur die bekannten Windows-only-Fehlschläge sind erlaubt.

Regeln für Änderungen (Sicherheit, Kompatibilität, CI, Release): [docs/engineering-rules.md](docs/engineering-rules.md). Geplante Entwicklung: [ROADMAP.de.md](ROADMAP.de.md). Die Projektseite (GitHub Pages) liegt in `site/` und wird bei Änderungen dort automatisch veröffentlicht.

## Lizenz

GPL-3.0 – siehe [LICENSE](LICENSE).
