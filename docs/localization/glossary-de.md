# German glossary

German is maintained by hand (#210); the translation script refuses `de`.
This glossary is what the German strings follow. Terms were checked against
macOS 27.2.1 (26B131), the `de` strings of FinderKit, Finder, Disk Utility and
System Settings. "Own" means macOS has no term for it.

## Style

- Informal: du, as macOS does. Never Sie. Possessives lower case: dein, deine.
- Buttons, menu items and actions in the infinitive (Löschen, Jetzt laden);
  instructions as du imperative (Wähle einen Ordner).
- Titles and labels in sentence case, as German macOS does: "Neuer Ordner".
- An ellipsis follows a no-break space: "Einstellungen …" (U+00A0, then …).
- Quotes are „ “. Numbers and units take a no-break space: "5 GB".
- "der Finder", "der Mac", with the article where a sentence needs one.
- One sentence, one statement. Plain words, no anglicisms where macOS has a
  German word. No dashes as punctuation.
- Delete: `löschen`, where files go away. Where Nimbus only forgets something
  and no file changes (a cloud, a bookmark, a list entry), say `entfernen`.
  Keep apart: `löschen` (gone), `entfernen` (taken off a list or this Mac),
  `ersetzen` (one file takes another's place), `überschreiben` (written over).
- Files a backup removes from its destination are `entfernt`, as the English
  leaves open whether they are deleted or moved to versions. Where the English
  says delete, it is `löschen`; "permanently" and "for good" are `endgültig`.
- A saved backup, a mount or a cloud that Nimbus only forgets is `entfernen`,
  even where the English button says Delete.
- Never soften "permanently": `endgültig`.
- "Free up" is `freigeben`, as in "Speicherplatz freigeben". "Free" as unused
  space is `frei` or `verfügbar`; as a price it is `kostenlos`.

## Terms

| English | Translation | Note |
|---|---|---|
| Keep Downloaded | Laden und behalten | FinderKit |
| Kept Downloaded | Downloads behalten | FinderKit, the state. The notice: "Geladene Objekte wurden behalten" |
| Allow Removing Download | Entfernen des Geladenen erlauben | Own, built on FinderKit's "Geladenes entfernen" |
| Remove Download | Geladenes entfernen | FinderKit. Plural: Downloads entfernen (Music) |
| Download Now | Jetzt laden | FinderKit |
| download | laden | Verb, FinderKit. Noun: Download |
| Downloaded | Geladen | FinderKit |
| downloaded files | geladene Dateien | |
| upload | hochladen | FinderKit "Uploading": Hochladen |
| Waiting to Upload | Auf Upload warten | FinderKit |
| Not Uploaded | Nicht übertragen | Music |
| Eject | Auswerfen | Finder |
| Trash | Papierkorb | Finder |
| Move to Trash | In den Papierkorb legen | Finder |
| Sign In | Anmelden | Music, System Settings |
| Sign Out | Abmelden | |
| sign-in | Anmeldung | Own: the saved account of a cloud |
| folder | Ordner | Finder |
| New Folder | Neuer Ordner | Finder |
| file | Datei | Finder |
| item | Objekt | Finder |
| cloud | Cloud | An account in Nimbus, "deine Clouds" |
| Remove Cloud | Cloud entfernen | See Style |
| bookmark | Lesezeichen | Safari |
| remote | Remote | Finder: "Remote". Prefer Cloud where the English allows it |
| service | Dienst | The company behind a cloud |
| mount | einbinden | Own, the verb for a network drive. Noun: Einbindung. Disk Utility's Aktivieren is avoided: it reads as a switch |
| unmount | trennen | Finder's Disconnect: Trennen |
| Mount Point | Einhängepunkt | |
| network drive | Netzlaufwerk | Own |
| network volume | Netzwerkvolume | Finder, "Servervolumes" |
| Finder drive | Finder-Laufwerk | Own |
| drive | Laufwerk | For an external disk: Festplatte or Laufwerk |
| Show in Finder | Im Finder zeigen | Finder |
| Connect | Verbinden | Finder |
| Disconnect | Trennen | Finder |
| backup | Backup | Finder, Time Machine. Plural: Backups |
| Back Up Now | Backup jetzt erstellen | Finder |
| back up | sichern | |
| transfer | Übertragung | Verb: übertragen |
| sync | synchronisieren | Finder. Noun: Synchronisierung |
| mirror | Spiegel | Own: a backup whose destination matches the source |
| Overwrite | Überschreiben | |
| Replace | Ersetzen | Finder |
| Keep Both | Beide behalten | Finder |
| Skip | Überspringen | Finder |
| Delete | Löschen | Finder |
| Delete Immediately | Sofort löschen | Finder |
| combine | Verbund | Own: a combine remote. The action Combine Clouds: Clouds zusammenführen |
| Home | Start | The Home screen in the sidebar |
| Lock with Keychain | Mit dem Schlüsselbund schützen | Own; "sperren" would read as macOS's keychain lock |
| Removal limit | Grenze für das Entfernen | Own |
| erase | löschen | Disk Utility, "Volume löschen" |
| permanently | endgültig | |
| Move | Bewegen | Finder, "Bewegen in" |
| Copy | Kopieren | Finder |
| Rename | Umbenennen | Finder |
| Restore | Wiederherstellen | |
| versions | Versionen | |
| Share Link | Freigabelink | Own; the action "Copy Link" is Link kopieren |
| Stop Sharing | Teilen beenden | |
| Encrypted Folder | Verschlüsselter Ordner | Disk Utility, "Verschlüsseln" |
| encrypt | verschlüsseln | Disk Utility |
| password | Passwort | Finder |
| passphrase | Passwort | macOS makes no difference. Key passphrase: Passwort des privaten Schlüssels |
| private key | privater Schlüssel | |
| Keychain | Schlüsselbund | |
| connection engine | Verbindungsdienst | Own |
| Settings | Einstellungen | System-wide |
| menu bar | Menüleiste | |
| sidebar | Seitenleiste | Finder |
| Locations | Orte | Finder sidebar |
| Login Items & Extensions | Anmeldeobjekte & Erweiterungen | System Settings |
| File Providers | Dateianbieter | System Settings |
| Quick Look | Schnellansicht | Finder |
| Preview | Vorschau | |
| Get Info | Informationen | Finder |
| Offline | Offline | |
| free up | freigeben | "Speicherplatz freigeben" |
| free space | freier Speicherplatz | |
| Done | Fertig | Finder |
| Cancel | Abbrechen | |
| Try Again | Erneut versuchen | |
