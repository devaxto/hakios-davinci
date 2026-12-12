# Wi-Fi su Redmi K20 / Mi 9T (davinci)

HakiOS usa WCN3990 tramite ICNSS, MPSS e ath10k SNOC. Il ramo davinci usa il proprio SMMU stream, `0x240`. La build in RAM richiede i file OEM del proprio telefono. Conservare firmware e snapshot radio nella directory locale indicata da `MPSS_FW`.

- `modem.mdt`, i segmenti `modem.bNN` e `wlanmdsp.mbn`.
- Il BDF selezionato dal sistema Android di quel telefono, indicato in `WIFI_BDF`.
- Gli snapshot originali `nv-modemst1`, `nv-modemst2`, `nv-fsg` e `nv-fsc`.

Con il toolchain consueto di HakiOS e il proprio input iOS 16.5 già preparati:

```bash
bash devices/davinci/build.sh kernel
MPSS_FW=/percorso/locale/davinci-fw WIFI_BDF="$WIFI_BDF" \
  bash devices/davinci/build.sh wifi-images
mkdir -p out/davinci
cat userland/flashboot.apfs userland/system.apfs > out/davinci/wifi-resident.apfs
```

La build controlla gli input e prepara `firmware-5.bin` e `0-rmtfs-ram` se mancano. L'immagine combinata contiene dati radio privati e va conservata in locale.

Dopo l'avvio del loader di davinci, caricare `out/davinci/wifi-resident.apfs` con `./xl ramdisk` e usare `WIFI_BDF="$WIFI_BDF" bash devices/davinci/build.sh wifi-run`. Il profilo usa il secondo volume APFS come root e lascia UFS e la persistenza disattivati. La verifica su telefono richiede scansione, associazione, assegnazione IP e traffico effettivo.
