# Sicherheit

English: [SECURITY.md](SECURITY.md)

## Eine Sicherheitslücke melden

Vertraulich über [GitHub Security Advisories](https://github.com/brummilab/Sweepr/security/advisories/new) melden. Bitte dafür kein öffentliches Issue eröffnen.

Eine Person pflegt Sweepr in ihrer Freizeit. Sicherheitsmeldungen haben Vorrang, eine Antwort kann aber dauern, und es gibt keine festen Fristen.

## Was in die Meldung gehört

- die Ausgabe von `sw --version` und wie Sweepr installiert wurde (Installer, portables ZIP oder Git-Klon)
- die Windows-Version
- der Befehl mit seinen Optionen und die Schritte zum Nachstellen
- was passiert ist und was erwartet war
- beim Löschen: der betroffene Pfad und die passenden Zeilen des Protokolls (`%USERPROFILE%\.config\sweepr\operations.log`, portabel `data\config\operations.log`)

Benutzer-, Rechner- und Firmennamen ersetzen.

## Unterstützte Versionen

Korrekturen gehen in den Zweig `main` und in das neueste Release. Ältere Releases erhalten keine.

## Was ein Sicherheitsproblem ist

- Sweepr löscht, verschiebt oder überschreibt etwas, das es nach den Grenzen unten behalten muss.
- Eine Vorschau löscht, deinstalliert oder ändert etwas am PC.
- Ein anderes Programm oder ein anderer Benutzer erhält über Sweepr Rechte oder lässt eigenen Code von Sweepr ausführen.
- Eine Installation oder ein Update entpackt oder startet eine Release-Datei, die nicht zur veröffentlichten Prüfsumme passt, oder holt sie von anderswo.

Das Folgende sind gewöhnliche Fehler; dafür bitte das [Fehlerformular](https://github.com/brummilab/Sweepr/issues/new?template=bug.yml) verwenden:

- ein Absturz, eine Fehlermeldung oder eine falsche Ausgabe ohne eine der Folgen oben
- Caches, die Programme nach `sw clean` neu aufbauen müssen
- was der Uninstaller eines anderen Programms tut
- Warnungen von Windows oder Virenscannern, weil die Dateien nicht signiert sind
- ein Fall, für den jemand schon Programme unter dem eigenen Konto ausführen können muss, solange Sweepr ihm nichts gibt, was er nicht schon hatte

## Schutzgrenzen

- Die Löschfunktionen von Sweepr verweigern `C:\Windows`, `C:\Program Files`, `C:\Program Files (x86)` und die Windows-Defender-Ordner mit allem darin, den Profilordner selbst sowie die Speicher von Windows für Anmeldedaten und Zertifikate. `sw clean` behält außerdem Schlüsselordner wie `.ssh` und `.aws` und die Daten der Browserprofile.
- `--dry-run` (`clean`, `uninstall`, `purge`, `optimize`, `features`, `remove`) zeigt, was geschehen würde, und entfernt nichts. Die Umgebungsvariable `SWEEPR_DRY_RUN=1` bewirkt bei diesen Befehlen dasselbe; mit ihr verschiebt auch `sw analyze` nichts, und Installer und `sw update` ändern nichts.
- `sw clean` und `sw purge` löschen endgültig. `sw clean` fragt nicht vorher, `sw purge` schon. Beide behalten die Pfade der Whitelist (`sw clean --whitelist`).
- `sw analyze` verschiebt nur in den Papierkorb. Wenn das nicht geht, bleibt der Eintrag. Links, Cloud-Einträge, geschützte Ordner und die Datenordner von Sweepr verschiebt es nicht, und die Whitelist liest es nicht.
- `sw uninstall` startet den Uninstaller des Programms selbst (Store-Apps werden samt ihren Daten entfernt) und löscht selbst keinen Ordner.
- Im Programmordner löscht `sw remove` nur Dateien, die gegenüber der Dateiliste von Sweepr unverändert sind oder die Sweepr selbst erzeugt. Geänderte und fremde Dateien bleiben.
- Sweepr fordert nie Administratorrechte an. Installer, `sw update` und `sw remove` verweigern eine PowerShell, die über die Benutzerkontensteuerung zum Administrator erhöht wurde.
- Die Release-Dateien, die Sweepr herunterlädt, kommen über HTTPS aus den Releases dieses Repositorys. Entpackt oder gestartet werden sie nur, wenn ihr SHA-256 zur `SHA256SUMS.txt` desselben Releases passt.

## Was diese Grenzen nicht abdecken

- Die Prüfsumme kommt von derselben Stelle wie die Datei. Sie zeigt, dass ein Download vollständig und der veröffentlichte ist, aber nicht, wer ihn veröffentlicht hat: Die Releases sind nicht code-signiert.
- Die Einzeiler im README holen ein Skript aus dem Zweig `main` und führen es ohne Prüfung aus. Wer das vermeiden will, lädt das Release-ZIP herunter und vergleicht die Prüfsumme von Hand.
- Uninstaller anderer Programme und die Windows-Werkzeuge, die `sw optimize` startet, arbeiten nach ihren eigenen Regeln.
