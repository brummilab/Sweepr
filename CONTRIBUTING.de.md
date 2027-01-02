# Mitmachen

English: [CONTRIBUTING.md](CONTRIBUTING.md)

## Fehler und Ideen

Beides ist willkommen. Ein Issue mit dem [Fehler- oder Ideenformular](https://github.com/brummilab/Sweepr/issues/new/choose) eröffnen, auf Deutsch oder Englisch. Issues sind öffentlich, deshalb vorher Benutzer-, Rechner- und Firmennamen aus Pfaden und Ausgaben entfernen.

## Code

Sweepr nimmt derzeit keinen Code von anderen an, deshalb bitte keine Pull Requests schicken. Wer etwas geändert haben möchte, beschreibt es in einem Issue; das hilft.

## Sicherheit

Eine Sicherheitslücke bitte nicht in einem öffentlichen Issue melden, sondern vertraulich, wie in [SECURITY.de.md](SECURITY.de.md) beschrieben.

## Selbst bauen und prüfen

Nötig sind Git und Go 1.26 oder neuer. Die PowerShell-Skripte laufen mit Windows PowerShell 5.1 unter Windows 10 oder 11; ihre Tests verwenden Pester 5 oder neuer, das die Testskripte für den eigenen Benutzer installieren, wenn es fehlt.

Unter Windows, im Ordner eines Klons:

```powershell
.\scripts\test.ps1              # Pester- und Go-Tests
.\scripts\build.ps1             # baut bin\analyze.exe und bin\status.exe
.\sweepr.ps1 clean --dry-run    # Vorschau aus dem Quelltext, entfernt nichts
```

Wenn Windows das Ausführen von Skripten nicht erlaubt, so starten: `powershell -ExecutionPolicy Bypass -File .\scripts\test.ps1`.

Unter Linux lassen sich der Go-Code und ein Teil der PowerShell-Tests prüfen:

```bash
gofmt -l cmd                    # gibt nichts aus, wenn der Code formatiert ist
go test ./cmd/...
GOOS=windows go build ./cmd/...
./scripts/gate.sh               # gofmt, go vet, Go-Tests, Windows-Build, PowerShell-Syntax und Pester
```

`gate.sh` braucht PowerShell 7 (`pwsh`, oder `PWSH` auf den Pfad setzen). Tests, die Windows brauchen, schlagen dort fehl; das Skript lässt nur die in `tests/linux-known-failures.txt` genannten zu.

Die Regeln für Änderungen am Code stehen in [docs/engineering-rules.md](docs/engineering-rules.md) (Englisch).

## Lizenz

GPL-3.0, siehe [LICENSE](LICENSE).
