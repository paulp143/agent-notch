# CLAUDE.md – Agent Notch

macOS-Notch-App, die den Status von Claude-Code-Sessions in der Notch zeigt. Berechtigungsanfragen und Fragen von Claude Code lassen sich in der Notch beantworten, ohne ins Terminal zu wechseln. Fork von [boring.notch](https://github.com/TheBoredTeam/boring.notch). Agent Notch ist ein unabhängiges Community-Projekt und steht in keiner Verbindung zu Anthropic oder TheBoredTeam.

**Status:** Frühe Entwicklung, keine automatischen Updates. Phasen 1–5 umgesetzt, erster Release v0.1.0 vorbereitet (ad-hoc signiert, nicht notarisiert). Offene Punkte stehen in den Issues des Repos.

## Priorität

1. **Performance vor Features.** Agent Notch läuft dauerhaft im Hintergrund. Der Socket-Server, das Hook-Skript und die Statusanzeige dürfen keine spürbare Last erzeugen.
2. **Keine Polling-Schleifen, wenn Events reichen.** Hook-Ereignisse, Socket-Nachrichten und Defaults-Änderungen sind die Auslöser. Timer nur dort, wo eine Zeitgrenze abläuft, etwa ein Reset-Zeitpunkt.
3. **Sicherheit der Socket-Schnittstelle.** Eingehende Nachrichten sind nicht vertrauenswürdig. Parsen und Validieren laufen zentral im Paket, Fehler dürfen die App nicht zum Absturz bringen.

## Repo-Struktur

```
Packages/AgentStatusCore/   Swift-Paket ohne UI: Hook-Protokoll, Session-Modell, Socket-Server,
                            Installer für settings.json, Statusline-Skript, Nutzungslimits
  Sources/                  Produktivcode
  Tests/                    XCTest-Tests (Skripte werden über /bin/sh ausgeführt)
boringNotch/                App-Code (SwiftUI/AppKit), Ordner AgentStatus/ für alles aus Agent Notch
boringNotch.xcodeproj/      Xcode-Projekt, das Paket wird als lokales Paket eingebunden
tasks/                      Pläne und Todo-Listen je Thema. Nicht im Repo versioniert (.git/info/exclude)
```

## Architekturregeln

- **`AgentStatusCore` importiert keine UI-Frameworks** (kein AppKit, SwiftUI, Combine). Der Kern läuft mit `swift test` auf der Kommandozeile.
- **Logik zuerst im Paket.** Parsing, Zusammenführung von Zuständen, Schwellen, Texte und das Mergen von `settings.json` liegen im Paket und haben Tests. Die App verdrahtet nur und zeichnet.
- **Wire-Formate sind Verträge.** Die Header `AGENTNOTCH/1`, `AGENTNOTCH/2` und `AGENTNOTCH-STATUS/1` ändern sich nicht stillschweigend. Neue Nachrichtenarten bekommen einen eigenen Header.
- **Fremde Konfiguration bleibt erhalten.** Installation und Deinstallation fassen nur eigene Einträge in `settings.json` an. Vor jeder Änderung entsteht ein Backup. Ungültiges JSON wird nie überschrieben.
- **Keine Dritt-Abhängigkeiten** ohne Nutzen und Performance-Kosten zu nennen und vorher freigeben zu lassen.

## Code-Stil

- Swift 5-Sprachmodus (`SWIFT_VERSION = 5.0`), `SWIFT_STRICT_CONCURRENCY = targeted` in der App, Swift-Tools 5.9 im Paket.
- Einrückung: 4 Leerzeichen.
- **Alle Quelldateien, Tests, Skripte, Konfigurationsdateien und Bezeichner sind auf Englisch.** Kommentare und Docstrings dürfen deutsch sein, wenn sie Projektentscheidungen erklären, sonst englisch.
- Keine Force-Unwraps (`!`) und kein `try!` im neuen Code. Ausnahmen nur mit Begründung im Kommentar.
- Keine Warnungen stehen lassen. Concurrency-Probleme löst man sauber, nicht mit `@unchecked Sendable` oder `nonisolated(unsafe)` ohne dokumentierten Grund.
- Bestehende Kommentare, Docstrings und Tests nicht ohne Grund löschen oder kürzen.
- Keine Abkürzungen durch Unterdrücken: keine Tests überspringen, keine Warnungen per Compiler-Direktive ausblenden.

## Befehle

Paket (ohne Xcode):

```bash
swift test --package-path Packages/AgentStatusCore
```

macOS-App bauen, ohne Signierung (wie im CI):

```bash
xcodebuild build -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug \
  -destination "platform=macOS" -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
```

Xcode-Projekt nicht per IDE-Speichern umschreiben lassen. Ändert ein Build `boringNotch/Localizable.xcstrings`, `Package.resolved` oder die `project.pbxproj` über das Gewollte hinaus, wird das vor dem Commit zurückgesetzt.

## Verifikation

- Ergebnisse erst melden, wenn `swift test` bzw. der `xcodebuild`-Lauf im Terminal grün durchgelaufen ist. Fehlschläge mit der Ausgabe nennen.
- Testläufe nur mit Freigabe des Nutzers und nie in einer Schleife. Schlägt ein Lauf fehl, Fehler melden und nachfragen.
- Was nicht gebaut oder ausgeführt werden konnte, klar benennen und nur das als geprüft melden, was gelesen oder getestet wurde.
- Änderungen am Verhalten in der Notch (Anzeige, Berechtigungen, Hooks) prüft der Nutzer am echten Mac. Unit-Tests ersetzen das nicht.

## Datenschutz

- Agent Notch sendet **keine** Daten ins Netz. Keine Telemetrie, keine Analytics-Bibliotheken, keine Netzwerkzugriffe.
- Prompts, Befehle, Dateiinhalte und Session-Daten werden nicht gespeichert, nicht protokolliert und nicht weitergegeben. Das gilt auch für Fehlermeldungen.
- Aus der Statusline übernimmt die App ausschließlich `rate_limits`. Alle anderen Felder werden nicht gelesen.
- Gespeichert wird nur, was die App zur Anzeige und zur Wiederherstellung braucht: letzter Stand der Nutzungslimits (Prozent und Reset-Zeit), die eigenen Einträge in `settings.json` und die bisherige fremde Statusline des Nutzers. Die fremde Statusline steht lokal in `statusline-original.json` und im Statusline-Skript, damit sie exakt wiederhergestellt und weiter ausgeführt werden kann. Beides liegt im Support-Ordner (0600 bzw. 0700) und wird bei der Deinstallation entfernt.
- Das Repo ist **öffentlich**. Keine Geheimnisse, keine persönlichen Daten, keine absoluten Pfade wie `/Users/…`, keine privaten E-Mail-Adressen in Code, Doku, Issues, PRs oder Commits.

## Workflow

Entwicklungsaufgaben: Plan (`tasks/plan-<thema>.md` mit Dateipfaden, Signaturen, Tests und Verifikationsbefehlen) → Umsetzung in kleinen Schritten mit Test → Review → Merge. Vor der Umsetzung wartet der Plan auf Freigabe.

- Jeder Schritt wird getestet, bevor der nächste beginnt. Ein Commit pro Schritt.
- Änderungen an der Oberfläche (Notch, Einstellungen, Abläufe) gelten erst nach Sichtprüfung durch den Nutzer.
- Vor jedem Merge ein Review mit Einordnung nach Critical, Required, Optional und Nit.

## Git

- Hauptbranch: `main`. Arbeit in Branches (`feat/…`, `fix/…`, `plan/…`), nie direkt auf `main`.
- Commit-Nachrichten: `feat(#N): …` bzw. `fix(#N): …`, Beschreibung auf Deutsch im Imperativ. Ohne Issue-Nummer: `feat(<thema>): …`.
- Commits und Pushes nur, wenn der Nutzer sie verlangt. Pull Requests und Merges nur nach ausdrücklicher Freigabe.
- Commit-Autor ist die GitHub-noreply-Adresse des Nutzers, nie die private Adresse. Vor dem ersten Commit einer Sitzung prüfen, dass `git config user.email` eine noreply-Adresse ist.
- Issues und PRs sind auf Deutsch.

## Offene Entscheidungen

Diese Punkte sind noch nicht entschieden. Vor der Umsetzung nachfragen:

- **Exakter Sprung ins Terminal** (Fenster oder Tab statt nur App aktivieren): ob und wie.
- **Nutzungslimits für Team- und Enterprise-Konten:** Die Statusline liefert dafür laut Doku keine Daten. Ob es einen anderen Weg gibt, ist offen.
- **Release-Signierung:** entschieden für v0.1.0: DMG ad-hoc signiert, keine Notarisierung, kein Apple-Developer-Konto, Updater (Sparkle) aus. Gatekeeper-Hinweise stehen im README.
