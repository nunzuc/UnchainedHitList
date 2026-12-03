# Unchained Hit List

Ein gildenintern geteiltes Kill-on-Sight (KoS) Addon für **WoW: Forever** (`1.60.1`).  
Alle Einträge und Löschungen werden automatisch im Hintergrund über den Gilden-Addon-Kanal (`GUILD`) in Echtzeit sowie beim Einloggen synchronisiert.

---

## Features

- **Automatischer Gilden-Sync:** Änderungen werden sofort an alle online befindlichen Gildenmitglieder übertragen und beim Einloggen automatisch nachgeholt.
- **Erkennung in Echtzeit:** Warnung per Raid-Warning-Banner, Sound und Chat-Meldung bei **Target**, **Mouseover** und **Nameplates**.
- **Minimap-Button:** Frei verschiebbarer Button am Rand der Minimap für schnellen Zugriff.
- **Rechtsklick-Menü:** Feindliche Spieler direkt über ihr Porträt oder ihren Namen im Chat auf die Hit List setzen.
- **Tastaturbelegung:** Eigene Keybinds unter *Esc → Tastaturbelegung → Unchained Hit List*.

---

## Chat-Befehle

| Befehl | Beschreibung |
| :--- | :--- |
| `/uhl` | Öffnet oder schließt das **Unchained Hit List**-Fenster |
| `/uhlt` | Setzt dein aktuelles Ziel sofort auf die Hit List (ohne Grund) |
| `/uhlt <Grund>` | Setzt dein aktuelles Ziel mit einem Grund auf die Hit List |
| `/uhl add <Name> <Grund>` | Fügt einen Spieler manuell per Namen zur Hit List hinzu |
| `/uhl target <Grund>` | Alternative zu `/uhlt`, um das aktuelle Ziel hinzuzufügen |
| `/uhl remove <Name>` | Entfernt einen Spieler von der Hit List (gildenweit) |
| `/uhl list` | Gibt die komplette aktuelle Hit List im Chat aus |
| `/uhl sync` | Stößt manuell einen vollständigen Abgleich mit der Gilde an |
| `/uhl clear` | Leert **nur deine eigene lokale** Datenbank (kein Gilden-Sync) |
| `/uhl debug` | Schaltet detaillierte Sync-Meldungen im Chat ein oder aus |

---

## Bedienung per Maus & Tastatur

- **Minimap-Button (Linksklick):** Öffnet/schließt das Hauptfenster.
- **Minimap-Button (Rechtsklick):** Setzt dein aktuelles feindliches Ziel sofort auf die Hit List.
- **Minimap-Button (Ziehen):** Verschiebt den Button frei um die Minimap.
- **Rechtsklick auf Spielerporträt / Chat-Name:** Wähle *„Auf Unchained Hit List setzen“* direkt im Kontextmenü.
- **Tastaturbelegung:** Unter `Esc` → `Tastaturbelegung` → `Unchained Hit List` lassen sich Tasten für *„Aktuelles Ziel auf Hit List setzen“* und *„Hit-List-Fenster öffnen/schließen“* belegen.

---

## Installation

1. Lade das Repository herunter (**Code → Download ZIP** oder über **Releases**).
2. Entpacke das Archiv in dein WoW-Verzeichnis:  
   `World of Warcraft\_forever_\Interface\AddOns\`
3. Stelle sicher, dass der Ordner exakt **`UnchainedHitList`** heißt (ohne `-main` o. Ä.) und darin direkt die Dateien `UnchainedHitList.toc` und `UnchainedHitList.lua` liegen.
4. Starte WoW neu oder gib im Spiel `/reload` ein.
