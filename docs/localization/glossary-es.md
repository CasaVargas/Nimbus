# Spanish glossary

Part of the translation prompt, and what the script checks (it only warns).
Checked against macOS 27.2.1 (26B131), the `es` strings. "419" gives macOS's
Latin American wording where it differs, for readers; don't use it.
"Own" means macOS has no term for it.

## Style

- Neutral Spanish, informal: tú, never usted or vosotros. Nouns and labels in
  sentence case: "Nueva carpeta".
- Buttons, menu items and actions in the infinitive (Eliminar); instructions in
  the tú imperative (Elige una carpeta).
- "el Finder" and "el Mac", with the article. Quotes are “ ”, as in macOS.
- The table gives dictionary forms. Inflect them: "version" is versión, "backups"
  is copias de seguridad.
- Delete: `eliminar`. macOS also says `eliminar` for "remove", so it fits where
  files go away: "Remove Download" and files a backup removes. Where Nimbus only
  forgets something and no file changes (a cloud, a bookmark, a list entry), say
  `quitar`, which nobody reads as deleting files.
- Keep apart: `eliminar` (gone), `quitar` (taken off a list), `reemplazar` (one
  file takes another's place), `sobrescribir` (written over).
- Never soften "permanently" or "for good": `definitivamente`.
- "Free up" is `liberar espacio`, never `gratis`. "Free" as a price is `gratis`;
  as unused space it is `libre`.

## Terms

| English | Translation | Note |
|---|---|---|
| Keep Downloaded | Conservar en dispositivo | Finder, N153.7. 419: Conservar la descarga |
| Kept Downloaded | Se conservará en el dispositivo | Finder, NE88.3.2. 419: Conservar descarga |
| Remove Download | Eliminar descarga | Finder, N153.4. Plural: Eliminar descargas |
| Download Now | Descargar ahora | Finder, N153.3 |
| download | descarga | Verb: descargar. Finder, Downloads |
| upload | cargar | Finder, "Waiting to Upload": Esperando para cargar |
| Not Uploaded | No cargado | TV |
| Eject | Expulsar | Finder, TL15 |
| trash | papelera | Finder. 419: basurero |
| Move to Trash | Trasladar a la papelera | Finder, AL13. 419: Transferir al basurero |
| Sign In | Iniciar sesión | System Settings (AppleIDSettings); Finder, NE104 |
| Sign Out | Cerrar sesión | iCloudSettings |
| sign-ins | inicios de sesión | Own: the saved accounts in rclone.conf |
| folder | carpeta | Finder |
| New Folder | Nueva carpeta | Finder, TL19 |
| file | archivo | StorageSettingsIntentsExtension |
| item | ítem | Finder, "Items": Ítems. 419: elemento |
| cloud | nube | An account in Nimbus, "tus nubes". TV, "Cloud": Nube |
| Remove Cloud | Quitar nube | Own: see Style |
| Remove Bookmark | Quitar marcador | Own: see Style |
| bookmark | marcador | Books |
| remote | remoto | Own: rclone's word for a cloud. Prefer nube where the English allows it |
| service | servicio | Own: the company behind a cloud |
| mount | montaje | The noun. Verb: montar (QuickLook, "Mount": Montar) |
| Mount Point | punto de montaje | Disk Utility |
| unmount | desmontar | Disk Utility |
| network drives | unidades de red | Singular: unidad de red. Own: macOS has no "network drive"; "External Drives": Unidades externas (ContentKit) |
| network volume | volumen de red | CoreServicesUIAgent |
| Finder drives | unidades del Finder | Singular: unidad del Finder. Own |
| Show in Finder | Mostrar en el Finder | Photos |
| Finder | Finder | Stays |
| Connect | Conectar | Finder, TL13 |
| Disconnect | Desconectar | Finder, MR10.1 |
| backup | copia de seguridad | AppleAccountUI. Plural: copias de seguridad. 419: respaldo |
| Back Up Now | Realizar copia de seguridad ahora | Finder, N169.26. 419: Realizar respaldo ahora |
| back up | copia de seguridad | "Realizar copia de seguridad" (AMPDevices). 419: Guardar respaldo |
| transfer | transferencia | Verb: transferir. PassKit, "Transfers": Transferencias |
| sync | sincronizar | Finder, N153.6. Noun: sincronización |
| mirror | espejo | Own: a backup whose destination matches the source. macOS's Duplicar is screen mirroring; don't use it |
| Overwrite | sobrescribir | TextEdit |
| Replace | reemplazar | FileProvider, Copy-Replace |
| Keep Both | Conservar ambos | FileProvider, Copy-Keep Both. Finder's dialog (PE111) says Guardar ambos; 419 Conservar ambos |
| Skip | omitir | Finder, AL6 |
| Delete | eliminar | FileProvider, ACTION_DELETE |
| erase | borrar | Disk Utility |
| permanently | definitivamente | Finder, "permanently erase". 419: permanentemente |
| Move | trasladar | Finder, MV12. 419: transferir, which would clash with transferencia |
| Rename | renombrar | Finder |
| Restore | restaurar | Finder, BU35 |
| versions | versiones | Singular: versión. Finder, N226 |
| Share Link | enlace compartido | Noun. ActionKit, "A shared link already exists": enlace compartido. FaceTime's Compartir enlace is the verb |
| Stop Sharing | Dejar de compartir | Home |
| Encrypted Folder | Carpeta encriptada | Finder, "Encrypted": Encriptado. System Information, "Encrypted Volume": Volumen encriptado |
| encrypt | encriptar | Mail, Preview; not cifrar |
| password | contraseña | Finder |
| passphrase | contraseña | Security; macOS makes no difference. Key passphrase: contraseña de la clave privada, so it isn't read as the account's password |
| private key | clave privada | Keychain Access |
| Keychain | llavero | Certificate Assistant |
| daemon | daemon | LoginItemsIntentsExtension |
| connection engine | motor de conexión | Own |
| Settings | Ajustes | Maps, and system-wide. 419: Configuración |
| menu bar | barra de menús | DesktopSettings |
| sidebar | barra lateral | AppKit, Toolbar |
| Locations | Ubicaciones | Finder, SD5 |
| Login Items | Ítems de inicio | System Settings. 419: Elementos de inicio |
| Preview | Previsualización | Finder, TL45. 419: Vista previa |
| Offline | sin conexión | PassKit |
| free up | liberar espacio | Photos: "Libera espacio adicional…" |
| Free Space | espacio libre | DiskManagement |
