# High-risk strings: es

Written by `python3 -m localize.localize`. A held string stays in English; its row shows the draft that failed.
"unchecked, will be retried" had no answer from the check: nothing is written, an outdated draft is removed, and the next run tries again.
"(not checked)" is a person's value, or a draft from before its key was high-risk: run `python3 -m localize.verify --locale es`.

## Nimbus/Nimbus/Resources/Localizable.xcstrings

| English | Translation | Back-translation | Held |
|---|---|---|---|
| %&#64; ended the session. Files already on this Mac are safe; new changes wait until you sign in. | %&#64; puso fin a la sesión. Los archivos que ya están en este Mac están a salvo; los cambios nuevos esperan hasta que inicies sesión. | %&#64; ended the session. The files that are already on this Mac are safe; new changes wait until you sign in. |  |
| %1\$&#64; then appears only inside %2\$&#64;. Its downloaded files, and changes not yet uploaded, are removed from this Mac; set Keep Downloaded again in the combine. Nothing changes in the cloud. | %1\$&#64; aparecerá entonces solo dentro de %2\$&#64;. Sus archivos descargados y los cambios que aún no se han cargado se eliminarán de este Mac; vuelve a activar Conservar en dispositivo en la combinación. No cambia nada en la nube. | %1\$&#64; will then appear only inside %2\$&#64;. Its downloaded files and the changes that have not yet been uploaded will be deleted from this Mac; turn Keep on device back on in the combination. Nothing changes in the cloud. |  |
| %&#64;, always skipped: versions are kept here | %&#64;, siempre se omite: aquí se conservan las versiones | %&#64;, it is always skipped: versions are kept here |  |
| %\#&#64;files&#64;, %\#&#64;moved&#64;.<br>files, one: %arg file backed up<br>files, other: %arg files backed up<br>moved, one: %arg moved to versions<br>moved, other: %arg moved to versions | %\#&#64;files&#64;, %\#&#64;moved&#64;.<br>files, many: %arg de archivos con copia de seguridad<br>files, one: %arg archivo con copia de seguridad<br>files, other: %arg archivos con copia de seguridad<br>moved, many: %arg trasladados a versiones<br>moved, one: %arg trasladado a versiones<br>moved, other: %arg trasladados a versiones | %\#&#64;files&#64;, %\#&#64;moved&#64;.<br>files, many: %arg files backed up<br>files, one: %arg file backed up<br>files, other: %arg files backed up<br>moved, many: %arg moved to versions<br>moved, one: %arg moved to versions<br>moved, other: %arg moved to versions |  |
| %\#&#64;files&#64;, %\#&#64;removed&#64;.<br>files, one: %arg file backed up<br>files, other: %arg files backed up<br>removed, one: %arg removed<br>removed, other: %arg removed | %\#&#64;files&#64;, %\#&#64;removed&#64;.<br>files, many: %arg de archivos con copia de seguridad<br>files, one: %arg archivo con copia de seguridad<br>files, other: %arg archivos con copia de seguridad<br>removed, many: %arg eliminados<br>removed, one: %arg eliminado<br>removed, other: %arg eliminados | %\#&#64;files&#64;, %\#&#64;removed&#64;.<br>files, many: %arg files backed up<br>files, one: %arg file backed up<br>files, other: %arg files backed up<br>removed, many: %arg deleted<br>removed, one: %arg deleted<br>removed, other: %arg deleted |  |
| one: %lld file not removed: kept downloaded, open, or not yet uploaded.<br>other: %lld files not removed: kept downloaded, open, or not yet uploaded. | many: %lld de archivos no eliminados: se conservan en el dispositivo, están abiertos o aún no se han cargado.<br>one: %lld archivo no eliminado: se conserva en el dispositivo, está abierto o aún no se ha cargado.<br>other: %lld archivos no eliminados: se conservan en el dispositivo, están abiertos o aún no se han cargado. | many: %lld files not deleted: they are kept on the device, are open or have not been uploaded yet.<br>one: %lld file not deleted: it is kept on the device, is open or has not been uploaded yet.<br>other: %lld files not deleted: they are kept on the device, are open or have not been uploaded yet. |  |
| %\#&#64;files&#64; will be copied and %\#&#64;replaced&#64;.<br>files, one: %arg file<br>files, other: %arg files<br>replaced, one: %arg replaced<br>replaced, other: %arg replaced | %\#&#64;files&#64; y %\#&#64;replaced&#64;.<br>files, many: Se copiarán %arg de archivos<br>files, one: Se copiará %arg archivo<br>files, other: Se copiarán %arg archivos<br>replaced, many: se reemplazarán %arg<br>replaced, one: se reemplazará %arg<br>replaced, other: se reemplazarán %arg | %\#&#64;files&#64; and %\#&#64;replaced&#64;.<br>files, many: %arg files will be copied<br>files, one: %arg file will be copied<br>files, other: %arg files will be copied<br>replaced, many: %arg will be replaced<br>replaced, one: %arg will be replaced<br>replaced, other: %arg will be replaced |  |
| %\#&#64;files&#64; will be copied, %\#&#64;replaced&#64; and %\#&#64;removed&#64;.<br>files, one: %arg file<br>files, other: %arg files<br>removed, one: %arg removed<br>removed, other: %arg removed<br>replaced, one: %arg replaced<br>replaced, other: %arg replaced | %\#&#64;files&#64;, %\#&#64;replaced&#64; y %\#&#64;removed&#64;.<br>files, many: Se copiarán %arg de archivos<br>files, one: Se copiará %arg archivo<br>files, other: Se copiarán %arg archivos<br>removed, many: se eliminarán %arg<br>removed, one: se eliminará %arg<br>removed, other: se eliminarán %arg<br>replaced, many: se reemplazarán %arg<br>replaced, one: se reemplazará %arg<br>replaced, other: se reemplazarán %arg | %\#&#64;files&#64;, %\#&#64;replaced&#64; and %\#&#64;removed&#64;.<br>files, many: %arg files will be copied<br>files, one: %arg file will be copied<br>files, other: %arg files will be copied<br>removed, many: %arg will be deleted<br>removed, one: %arg will be deleted<br>removed, other: %arg will be deleted<br>replaced, many: %arg will be replaced<br>replaced, one: %arg will be replaced<br>replaced, other: %arg will be replaced |  |
| one: %lld moved to versions.<br>other: %lld moved to versions. | many: %lld trasladados a versiones.<br>one: %lld trasladado a versiones.<br>other: %lld trasladados a versiones. | many: %lld moved to versions.<br>one: %lld moved to versions.<br>other: %lld moved to versions. |  |
| one: %lld of these are already in that folder.<br>other: %lld of these are already in that folder. | many: %lld de estos ya están en esa carpeta.<br>one: %lld de estos ya está en esa carpeta.<br>other: %lld de estos ya están en esa carpeta. | many: %lld of these are already in that folder.<br>one: %lld of these is already in that folder.<br>other: %lld of these are already in that folder. |  |
| one: %lld removed.<br>other: %lld removed. | many: %lld eliminados.<br>one: %lld eliminado.<br>other: %lld eliminados. | many: %lld deleted.<br>one: %lld deleted.<br>other: %lld deleted. |  |
| 1 year | 1 año | 1 year |  |
| 30 days | 30 días | 30 days |  |
| 90 days | 90 días | 90 days |  |
| A copied file didn't match the original's checksum, so rclone removed the bad copy. Try the transfer again. | Un archivo copiado no coincidía con la suma de comprobación del original, así que rclone eliminó la copia defectuosa. Vuelve a intentar la transferencia. | A copied file did not match the checksum of the original, so rclone deleted the faulty copy. Try the transfer again. |  |
| A run that reaches the limit stops after removing that many files. With versions on, those files are kept in versions. | Una ejecución que alcanza el límite se detiene tras eliminar esa cantidad de archivos. Con las versiones activadas, esos archivos se conservan en versiones. | A run that reaches the limit stops after deleting that number of files. With versions turned on, those files are kept in versions. |  |
| Add only | Solo añadir | Add only |  |
| Allow Removing Download | Permitir eliminar descarga | Allow deleting download |  |
| Allow removing download of \${files} | Permitir eliminar la descarga de \${files} | Allow deleting the download of \${files} |  |
| Anyone with the link can open it. | Cualquiera con el enlace puede abrirlo. | Anyone with the link can open it. |  |
| Anyone with the link can open “%&#64;”. | Cualquiera con el enlace puede abrir “%&#64;”. | Anyone with the link can open “%&#64;”. |  |
| Approve | Aprobar | Approve |  |
| Approve and Back Up Now | Aprobar y realizar copia de seguridad ahora | Approve and perform backup now |  |
| At least %lld characters | Al menos %lld caracteres | At least %lld characters |  |
| Back Up Now | Realizar copia de seguridad ahora | Perform backup now |  |
| Choose an empty or new folder, or one you encrypted before with Nimbus or rclone. | Elige una carpeta vacía o nueva, o una que ya hayas encriptado con Nimbus o rclone. | Choose an empty or new folder, or one that you have already encrypted with Nimbus or rclone. |  |
| Confirm Password | Confirmar contraseña | Confirm password |  |
| Copy | Copiar | Copy |  |
| Couldn't Delete | No se pudo eliminar | Could not delete |  |
| Couldn't stop sharing: %&#64; | No se pudo dejar de compartir: %&#64; | Could not stop sharing: %&#64; |  |
| Delete | Eliminar | Delete |  |
| Delete Backup | Eliminar copia de seguridad | Delete backup |  |
| Delete files permanently | Eliminar archivos definitivamente | Delete files permanently |  |
| Delete | Eliminar | Delete |  |
| Delete the backup “%&#64;”? | ¿Eliminar la copia de seguridad “%&#64;”? | Delete the backup “%&#64;”? |  |
| Delete this mount? | ¿Eliminar este montaje? | Delete this mount? |  |
| Delete… | Eliminar… | Delete… |  |
| Destination | Destino | Destination |  |
| Discard &amp; Save | Descartar y guardar | Discard and save |  |
| Discard Failed Uploads? | ¿Descartar las cargas fallidas? | Discard the failed uploads? |  |
| Downloads when you open it. macOS can remove the download to free space. | Se descarga al abrirlo. macOS puede eliminar la descarga para liberar espacio. | It is downloaded when you open it. macOS can delete the download to free up space. |  |
| Earlier copies the service kept of this file. | Copias anteriores que el servicio guardó de este archivo. | Previous copies that the service saved of this file. |  |
| Every backup shows a preview before it removes or replaces anything. | Cada copia de seguridad muestra una previsualización antes de eliminar o reemplazar algo. | Each backup shows a preview before deleting or replacing anything. |  |
| Evicted | Descarga eliminada | Download deleted |  |
| Evicted from local cache | Descarga eliminada de la caché local | Download deleted from the local cache |  |
| Existing destination files are preserved unless they share a name. | Los archivos que ya existen en el destino se conservan, salvo que tengan el mismo nombre. | Files that already exist at the destination are kept, unless they have the same name. |  |
| Files already backed up stay where they are. | Los archivos que ya tienen copia de seguridad se quedan donde están. | Files that already have a backup stay where they are. |  |
| Files are encrypted on this Mac before they're uploaded. The cloud only sees scrambled names and contents. | Los archivos se encriptan en este Mac antes de cargarse. La nube solo ve nombres y contenidos ininteligibles. | Files are encrypted on this Mac before being uploaded. The cloud only sees unintelligible names and contents. |  |
| Files removed from the source will be deleted from %&#64; for good. | Los archivos que se quiten del origen se eliminarán definitivamente de %&#64;. | Files that are removed from the source will be permanently deleted from %&#64;. |  |
| Files removed from the source will be deleted from the destination for good. | Los archivos que se quiten del origen se eliminarán definitivamente del destino. | Files that are removed from the source will be permanently deleted from the destination. |  |
| Files stay in your clouds and in Finder, and download again when you open them. | Los archivos permanecen en tus nubes y en el Finder, y se descargan de nuevo cuando los abres. | Files remain in your clouds and in the Finder, and are downloaded again when you open them. |  |
| Finder checks every folder again the next time you open it. Files in your clouds and on this Mac aren't touched. | El Finder volverá a comprobar cada carpeta la próxima vez que la abras. Los archivos de tus nubes y de este Mac no se tocan. | The Finder will check each folder again the next time you open it. The files in your clouds and on this Mac are not touched. |  |
| Forever | Para siempre | Forever |  |
| From | De | From |  |
| I've saved this password somewhere safe | He guardado esta contraseña en un lugar seguro | I have saved this password in a safe place |  |
| If a file already exists | Si un archivo ya existe | If a file already exists |  |
| If a file exists: | Si un archivo existe: | If a file exists: |  |
| If you forget this password, nobody can recover these files. Not even Nimbus. | Si olvidas esta contraseña, nadie podrá recuperar estos archivos. Ni siquiera Nimbus. | If you forget this password, no one will be able to recover these files. Not even Nimbus. |  |
| In another folder | En otra carpeta | In another folder |  |
| Inside the destination | Dentro del destino | Inside the destination |  |
| It would have removed more files than its limit allows. Review it, then approve it to continue. | Habría eliminado más archivos de los que permite su límite. Revísala y luego apruébala para continuar. | It would have deleted more files than its limit allows. Review it and then approve it to continue. |  |
| It would have removed more files than the limit allows. Open Nimbus to preview it. | Habría eliminado más archivos de los que permite el límite. Abre Nimbus para previsualizarla. | It would have deleted more files than the limit allows. Open Nimbus to preview it. |  |
| one: It would have removed more than %lld file. Open Nimbus to preview it.<br>other: It would have removed more than %lld files. Open Nimbus to preview it. | many: Habría eliminado más de %lld de archivos. Abre Nimbus para previsualizarla.<br>one: Habría eliminado más de %lld archivo. Abre Nimbus para previsualizarla.<br>other: Habría eliminado más de %lld archivos. Abre Nimbus para previsualizarla. | many: It would have deleted more than %lld of files. Open Nimbus to preview it.<br>one: It would have deleted more than %lld file. Open Nimbus to preview it.<br>other: It would have deleted more than %lld files. Open Nimbus to preview it. |  |
| Its downloaded files, and changes not yet uploaded, are removed from this Mac. Nothing changes in the cloud. | Sus archivos descargados y los cambios que aún no se han cargado se eliminan de este Mac. No cambia nada en la nube. | Its downloaded files and the changes that have not yet been uploaded are deleted from this Mac. Nothing changes in the cloud. |  |
| Keep \${files} downloaded | Conservar \${files} en el dispositivo | Keep \${files} on the device |  |
| Keep Both | Conservar ambos | Keep both |  |
| Keep Downloaded | Conservar en dispositivo | Keep on device |  |
| Keep for | Conservar durante | Keep for |  |
| Keep on this Mac | Conservar en este Mac | Keep on this Mac |  |
| Keep replaced and removed files | Conservar archivos reemplazados y eliminados | Keep replaced and deleted files |  |
| Keep them | Conservarlos | Keep them |  |
| Keep two places in sync | Mantener dos lugares sincronizados | Keep two places synchronized |  |
| Keychain refused to save the password. | El llavero se negó a guardar la contraseña. | The keychain refused to save the password. |  |
| Keychain: Could not generate a password. | Llavero: no se pudo generar una contraseña. | Keychain: a password could not be generated. |  |
| Lets macOS remove the downloaded copies of files or folders in your clouds when it needs space. | Permite que macOS elimine las copias descargadas de archivos o carpetas de tus nubes cuando necesite espacio. | Allows macOS to delete the downloaded copies of files or folders from your clouds when it needs space. |  |
| Lock saved sign-ins with Keychain | Bloquear inicios de sesión guardados con el llavero | Lock saved sign-ins with the keychain |  |
| Lock with Keychain | Bloquear con el llavero | Lock with the keychain |  |
| Make this version the current file | Hacer de esta versión el archivo actual | Make this version the current file |  |
| Makes a link anyone can open for a file or folder in one of your clouds, and copies it. | Crea un enlace que cualquiera puede abrir para un archivo o carpeta de una de tus nubes, y lo copia. | Creates a link that anyone can open for a file or folder in one of your clouds, and copies it. |  |
| Mirror | Espejo | Mirror |  |
| New and changed files are copied. Nothing is ever removed from the destination. | Los archivos nuevos y modificados se copian. Nunca se elimina nada del destino. | New and modified files are copied. Nothing is ever deleted from the destination. |  |
| Nimbus couldn't read your saved backups, so it set the file aside and started a new list. | Nimbus no pudo leer tus copias de seguridad guardadas, así que apartó el archivo y empezó una lista nueva. | Nimbus could not read your saved backups, so it set the file aside and started a new list. |  |
| Nimbus disconnects it from Finder and forgets this setup. Files in the cloud aren't affected. | Nimbus lo desconecta del Finder y olvida esta configuración. Los archivos de la nube no se ven afectados. | Nimbus disconnects it from the Finder and forgets this configuration. The files in the cloud are not affected. |  |
| Nimbus forgets how to reach this cloud. Files stored in the cloud aren't affected. | Nimbus olvida cómo conectarse a esta nube. Los archivos almacenados en la nube no se ven afectados. | Nimbus forgets how to connect to this cloud. The files stored in the cloud are not affected. |  |
| Nimbus lost track of this run when its connection engine restarted. It may not have finished. | Nimbus perdió el rastro de esta ejecución cuando se reinició su motor de conexión. Es posible que no haya terminado. | Nimbus lost track of this run when its connection engine restarted. It may not have finished. |  |
| Nimbus remembers what Finder has already seen so it only shows changes. Resetting makes Finder check every folder again. Your files aren't touched. | Nimbus recuerda lo que el Finder ya ha visto para mostrar solo los cambios. Al restablecer, el Finder vuelve a comprobar todas las carpetas. Tus archivos no se tocan. | Nimbus remembers what the Finder has already seen in order to show only the changes. When resetting, the Finder checks all the folders again. Your files are not touched. |  |
| No earlier versions. The service may not keep them for this bucket: turn on versioning there to start keeping them. | No hay versiones anteriores. Es posible que el servicio no las conserve para este bucket: activa ahí el control de versiones para empezar a conservarlas. | There are no previous versions. The service may not keep them for this bucket: enable version control there to start keeping them. |  |
| Nothing | Nada | Nothing |  |
| Overwrite | Sobrescribir | Overwrite |  |
| Password | Contraseña | Password |  |
| Password | Contraseña | Password |  |
| Removal limit | Límite de eliminación | Deletion limit |  |
| Remove | Quitar | Remove |  |
| Remove %&#64; from Nimbus? | ¿Quitar %&#64; de Nimbus? | Remove %&#64; from Nimbus? |  |
| Remove %&#64;? | ¿Quitar %&#64;? | Remove %&#64;? |  |
| Remove (%lld) | Eliminar (%lld) | Delete (%lld) | held |
| Remove All Downloads… | Eliminar todas las descargas… | Delete all downloads… |  |
| Remove Cloud… | Quitar nube… | Remove cloud… |  |
| Remove Downloads | Eliminar descargas | Delete downloads |  |
| Remove Downloads… | Eliminar descargas… | Delete downloads… |  |
| Remove all downloaded files? | ¿Eliminar todos los archivos descargados? | Delete all downloaded files? |  |
| Remove cloud | Quitar nube | Remove cloud |  |
| Remove | Quitar | Remove |  |
| Remove downloaded files from %&#64;? | ¿Eliminar los archivos descargados de %&#64;? | Delete the downloaded files from %&#64;? |  |
| Remove downloads from %&#64; | Eliminar descargas de %&#64; | Delete downloads from %&#64; |  |
| Remove this cloud before saving. | Quita esta nube antes de guardar. | Remove this cloud before saving. |  |
| Remove… | Quitar… | Remove… |  |
| Removing downloads frees space on this Mac. Files stay in your clouds and in Finder, and download again when you open them. Files you keep downloaded aren't removed. | Al eliminar las descargas se libera espacio en este Mac. Los archivos siguen en tus nubes y en el Finder, y se descargan de nuevo cuando los abres. Los archivos que conservas en el dispositivo no se eliminan. | Deleting the downloads frees up space on this Mac. The files remain in your clouds and in the Finder, and are downloaded again when you open them. The files you keep on the device are not deleted. |  |
| Removing downloads from %&#64; | Eliminando descargas de %&#64; | Deleting downloads from %&#64; |  |
| Rename | Renombrar | Rename |  |
| Renaming or removing a folder removes its downloaded files, and changes not yet uploaded, from this Mac. | Al renombrar o quitar una carpeta se eliminan de este Mac sus archivos descargados y los cambios que aún no se han cargado. | Renaming or removing a folder deletes from this Mac its downloaded files and the changes that have not yet been uploaded. |  |
| Replace | Reemplazar | Replace |  |
| Replace (%lld) | Reemplazar (%lld) | Replace (%lld) |  |
| Replaced and removed files are kept in %&#64;. | Los archivos reemplazados y eliminados se conservan en %&#64;. | Replaced and deleted files are kept in %&#64;. |  |
| Reset | Restablecer | Reset |  |
| Reset Finder change records | Restablecer registros de cambios del Finder | Reset Finder change logs |  |
| Reset Finder change records? | ¿Restablecer los registros de cambios del Finder? | Reset the Finder change logs? |  |
| Reset… | Restablecer… | Reset… |  |
| Restore | Restaurar | Restore |  |
| Restore the version saved %&#64;? | ¿Restaurar la versión guardada el %&#64;? | Restore the version saved on %&#64;? |  |
| Restore… | Restaurar… | Restore… |  |
| Run Backup | Ejecutar copia de seguridad | Run backup |  |
| Salt password | Contraseña salt | Salt password |  |
| Sharing stopped. The old link no longer works. | Se dejó de compartir. El enlace anterior ya no funciona. | Sharing was stopped. The previous link no longer works. |  |
| Sign-ins are saved in rclone.conf as plain text, where the rclone command line can read them. Locking encrypts them with a key kept in your Keychain. | Los inicios de sesión se guardan en rclone.conf como texto sin formato, donde la línea de comandos de rclone puede leerlos. Al bloquear, se encriptan con una clave guardada en tu llavero. | Logins are saved in rclone.conf as plain text, where the rclone command line can read them. When locking, they are encrypted with a key saved in your keychain. |  |
| Sign-ins in rclone.conf are encrypted with a key in your Keychain. To use the rclone command line, set: | Los inicios de sesión de rclone.conf están encriptados con una clave de tu llavero. Para usar la línea de comandos de rclone, define: | The logins in rclone.conf are encrypted with a key from your keychain. To use the rclone command line, set: |  |
| Sign-ins in rclone.conf are encrypted, but not with a key in your Keychain. To unlock it, run rclone config encryption remove in Terminal with its password, then reopen Settings. | Los inicios de sesión de rclone.conf están encriptados, pero no con una clave de tu llavero. Para desbloquearlo, ejecuta rclone config encryption remove en Terminal con su contraseña y vuelve a abrir los ajustes. | The logins in rclone.conf are encrypted, but not with a key from your keychain. To unlock it, run rclone config encryption remove in Terminal with its password and reopen the settings. |  |
| Skip | Omitir | Skip |  |
| Skip | Omitir | Skip |  |
| Source | Origen | Source |  |
| Start Sync | Iniciar sincronización | Start synchronization |  |
| Stop Sharing | Dejar de compartir | Stop sharing |  |
| Stop a run that would remove more than | Detener una ejecución que eliminaría más de | Stop a run that would delete more than |  |
| one: Stopped %1\$&#64;: would remove more than %2\$lld file<br>other: Stopped %1\$&#64;: would remove more than %2\$lld files | many: Detenida %1\$&#64;: eliminaría más de %2\$lld de archivos<br>one: Detenida %1\$&#64;: eliminaría más de %2\$lld archivo<br>other: Detenida %1\$&#64;: eliminaría más de %2\$lld archivos | many: Stopped %1\$&#64;: it would delete more than %2\$lld of files<br>one: Stopped %1\$&#64;: it would delete more than %2\$lld file<br>other: Stopped %1\$&#64;: it would delete more than %2\$lld files |  |
| Stops waiting and discards the partial remote. | Deja de esperar y descarta la nube a medio añadir. | Stop waiting and discard the half-added cloud. |  |
| Sync | Sincronizar | Synchronize |  |
| Sync will make the destination identical to the source. Files in the destination not in the source will be deleted. | Sincronizar hará que el destino sea idéntico al origen. Los archivos del destino que no estén en el origen se eliminarán. | Synchronizing will make the destination identical to the source. Files in the destination that are not in the source will be deleted. |  |
| Target | Destino | Destination |  |
| The destination becomes an exact mirror of the source. | El destino se convertirá en un espejo exacto del origen. | The destination will become an exact mirror of the source. |  |
| The destination matches the source. Files you delete here are moved to versions there. | El destino coincide con el origen. Los archivos que elimines aquí se trasladan a versiones allí. | The destination matches the source. Files you delete here are moved to versions there. |  |
| The destination matches the source. Files you delete here are removed there too. | El destino coincide con el origen. Los archivos que elimines aquí también se eliminan allí. | The destination matches the source. Files you delete here are also deleted there. |  |
| The folder "%1\$&#64;" was used for %2\$&#64; until now. Use a different name, or remove it and save first. | La carpeta “%1\$&#64;” se usaba para %2\$&#64; hasta ahora. Usa otro nombre, o quítala y guarda primero. | The folder “%1\$&#64;” was being used for %2\$&#64; until now. Use another name, or remove it and save first. |  |
| The password is saved in rclone.conf, scrambled but not encrypted. Turn on \*\*Settings › Advanced › Lock with Keychain\*\* to encrypt it. | La contraseña se guarda en rclone.conf, ofuscada pero no encriptada. Activa \*\*Ajustes › Avanzado › Bloquear con el llavero\*\* para encriptarla. | The password is saved in rclone.conf, obfuscated but not encrypted. Turn on \*\*Settings › Advanced › Lock with the keychain\*\* to encrypt it. |  |
| The passwords don't match. | Las contraseñas no coinciden. | The passwords do not match. |  |
| The rest of %&#64; leaves Finder too. | El resto de %&#64; también deja de estar en el Finder. | The rest of %&#64; also stops being in the Finder. |  |
| These folders have changes that haven't finished uploading and will be discarded when you save:<br><br>%&#64; | Estas carpetas tienen cambios que no han terminado de cargarse y se descartarán al guardar:<br><br>%&#64; | These folders have changes that have not finished uploading and will be discarded when saving:<br><br>%&#64; |  |
| one: This backup will move %1\$lld files out of %2\$&#64; into versions.<br>other: This backup will move %1\$lld files out of %2\$&#64; into versions. | many: Esta copia de seguridad trasladará %1\$lld de archivos de %2\$&#64; a versiones.<br>one: Esta copia de seguridad trasladará %1\$lld archivo de %2\$&#64; a versiones.<br>other: Esta copia de seguridad trasladará %1\$lld archivos de %2\$&#64; a versiones. | many: This backup will move %1\$lld of files from %2\$&#64; to versions.<br>one: This backup will move %1\$lld file from %2\$&#64; to versions.<br>other: This backup will move %1\$lld files from %2\$&#64; to versions. |  |
| one: This backup will permanently delete %1\$lld files from %2\$&#64;.<br>other: This backup will permanently delete %1\$lld files from %2\$&#64;. | many: Esta copia de seguridad eliminará definitivamente %1\$lld de archivos de %2\$&#64;.<br>one: Esta copia de seguridad eliminará definitivamente %1\$lld archivo de %2\$&#64;.<br>other: Esta copia de seguridad eliminará definitivamente %1\$lld archivos de %2\$&#64;. | many: This backup will permanently delete %1\$lld of files from %2\$&#64;.<br>one: This backup will permanently delete %1\$lld file from %2\$&#64;.<br>other: This backup will permanently delete %1\$lld files from %2\$&#64;. |  |
| This folder already has files, and none of them open with that password. Check the password, or choose an empty folder. | Esta carpeta ya tiene archivos y ninguno se abre con esa contraseña. Comprueba la contraseña o elige una carpeta vacía. | This folder already has files and none of them opens with that password. Check the password or choose an empty folder. |  |
| one: This would remove more than %lld file, so the removal limit would stop it. Check the list, then edit the backup to raise or turn off the limit.<br>other: This would remove more than %lld files, so the removal limit would stop it. Check the list, then edit the backup to raise or turn off the limit. | many: Esto eliminaría más de %lld de archivos, así que el límite de eliminación lo detendría. Revisa la lista y después edita la copia de seguridad para aumentar o desactivar el límite.<br>one: Esto eliminaría más de %lld archivo, así que el límite de eliminación lo detendría. Revisa la lista y después edita la copia de seguridad para aumentar o desactivar el límite.<br>other: Esto eliminaría más de %lld archivos, así que el límite de eliminación lo detendría. Revisa la lista y después edita la copia de seguridad para aumentar o desactivar el límite. | many: This would delete more than %lld of files, so the deletion limit would stop it. Review the list and then edit the backup to raise or turn off the limit.<br>one: This would delete more than %lld file, so the deletion limit would stop it. Review the list and then edit the backup to raise or turn off the limit.<br>other: This would delete more than %lld files, so the deletion limit would stop it. Review the list and then edit the backup to raise or turn off the limit. |  |
| To | A | To |  |
| Top-level folders in this cloud are fixed by its configuration. Deleting one would erase everything inside it, so Nimbus doesn't allow it. | Las carpetas de nivel superior de esta nube las fija su configuración. Eliminar una borraría todo lo que contiene, así que Nimbus no lo permite. | The top-level folders of this cloud are fixed by its configuration. Deleting one would erase everything it contains, so Nimbus does not allow it. |  |
| Turn off this item's share link | Desactivar el enlace compartido de este ítem | Turn off the shared link of this item |  |
| Type it again | Escríbela otra vez | Write it again |  |
| Use at least %lld characters. | Usa al menos %lld caracteres. | Use at least %lld characters. |  |
| Versions are kept here, so they are never backed up or removed. | Las versiones se conservan aquí, así que nunca se incluyen en las copias de seguridad ni se eliminan. | Versions are kept here, so they are never included in backups nor deleted. |  |
| files | archivos | files |  |
| one: macOS may now remove the download of %lld item.<br>other: macOS may now remove the download of %lld items. | many: Ahora macOS puede eliminar la descarga de %lld de ítems.<br>one: Ahora macOS puede eliminar la descarga de %lld ítem.<br>other: Ahora macOS puede eliminar la descarga de %lld ítems. | many: Now macOS can remove the download of %lld of items.<br>one: Now macOS can remove the download of %lld item.<br>other: Now macOS can remove the download of %lld items. |  |
| rclone.conf didn't change. Nothing was lost; it's back as it was. | rclone.conf no cambió. No se perdió nada; está como estaba. | rclone.conf did not change. Nothing was lost; it is as it was. |  |
| rclone.conf is locked with a password Nimbus doesn't have. | rclone.conf está protegido con una contraseña que Nimbus no tiene. | rclone.conf is protected with a password that Nimbus does not have. |  |
| “%&#64;” is already in that folder. | “%&#64;” ya está en esa carpeta. | “%&#64;” is already in that folder. |  |
| “%&#64;” is no longer configured. Remove it or pick another cloud. | “%&#64;” ya no está configurada. Quítala o elige otra nube. | “%&#64;” is no longer configured. Remove it or choose another cloud. |  |
| “%&#64;” is replaced with this version. The current file is kept as an earlier version. | “%&#64;” se reemplazará por esta versión. El archivo actual se conservará como versión anterior. | “%&#64;” will be replaced by this version. The current file will be kept as a previous version. |  |

## Nimbus/Nimbus/Resources/AppShortcuts.xcstrings

| English | Translation | Back-translation | Held |
|---|---|---|---|
| Allow removing download with \${applicationName} | Permitir eliminar la descarga con \${applicationName} | Allow removing the download with \${applicationName} |  |
| Keep downloaded with \${applicationName} | Conservar en dispositivo con \${applicationName} | Keep on device with \${applicationName} |  |

## Nimbus/FileProviderExtension/Localizable.xcstrings

| English | Translation | Back-translation | Held |
|---|---|---|---|
| Allow Removing Download | Permitir eliminar descarga | Allow deleting download |  |
| Keep Downloaded | Conservar en dispositivo | Keep on device |  |
