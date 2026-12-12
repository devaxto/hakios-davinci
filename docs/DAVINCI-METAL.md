# HakiOS davinci GPU e Metal

Il commit `dd725cd06ab3af2118c934a78a709762841d1bec` di HakiOS configura alcune basi MMIO SM7150. L'inizializzazione GPU termina prima della sequenza GMU/GPUCC per davinci. Di conseguenza il kernel non pubblica il servizio HakiosGPU per il rendering accelerato.
[Driver davinci](https://github.com/devaxto/hakios-davinci/blob/dd725cd06ab3af2118c934a78a709762841d1bec/xnu/files/bsd/dev/hakios.adreno.c)

## Driver XNU di riferimento

Il port sunfish di lopro104 contiene un driver SM7150/Adreno 618 sotto XNU 8796.121.2, la stessa versione usata da davinci. Il sorgente documenta la sequenza a 21 passi e il comportamento misurato su Pixel 4a. I valori specifici del telefono vanno confrontati con il DTB davinci prima di abilitare la sequenza.
[Driver Adreno 618 per XNU 8796](https://github.com/lopro104/ios-sunfish/blob/e52bf4dd4ffdf75a2ea13442a15ecd56b41621df/hakios/devices/sunfish/drivers/gpu/hakios.adreno_a618.c)

| Controllo | Evidenza |
| --- | --- |
| Identità GPU | Adreno 618, `0x06010800` |
| Finestra GPU | `0x05000000`, GMU `0x0506a000`, IOMMU `0x05040000` nel DTS downstream |
| Shader firmato | Il DTS downstream specifica `a615_zap`. L'indirizzo `pil_gpu_mem` è `0x97715000`, dimensione `0x2000`. Sunfish usa `0x98f95000`. Il DTB del telefono avviato deve confermare la riserva prima del caricamento. |
| Firmware GMU | Il driver sunfish usa `a618_gmu.bin`, il catalogo Linux SM7150 usa `a630_gmu.bin`. La scelta va basata sugli input OEM e sulla compatibilità con il caricatore GMU. |
| SQE e GMEM | `a630_sqe.fw`, GMEM 512 KiB nel catalogo Linux. |

[DTS GPU downstream](https://github.com/LineageOS/android_kernel_xiaomi_sm6150/blob/HEAD/arch/arm64/boot/dts/qcom/sdmmagpie-gpu.dtsi) · [DTS delle regioni riservate](https://github.com/LineageOS/android_kernel_xiaomi_sm6150/blob/HEAD/arch/arm64/boot/dts/qcom/sdmmagpie.dtsi) · [Catalogo Linux A6xx](https://github.com/torvalds/linux/blob/master/drivers/gpu/drm/msm/adreno/a6xx_catalog.c)

## Backend Metal del K20 Pro

L'esperimento Raphael V24 implementa Metal per iOS 16.5 con AIR → SPIR-V → Vulkan → Turnip → NativeAdreno. Il progetto riporta compute, render, import di superfici e readback verificati sulla A640. Il kernel davinci espone invece le richieste MSM DRM attraverso HakiosGPU. Il trasporto, il modello di memoria e la configurazione Turnip devono corrispondere al kernel e alla A618. La sequenza GMU/GPUCC e i parametri del Pro sono specifici di SM8150.
[Sorgente Raphael applicazioni Metal V24](https://github.com/yfl520/hackios-raphael/tree/56b4ec4368e3cdfc2131592796d379806f52b82d/experiments/metal-apps-v24)

## Verifica su davinci

1. Avviare in RAM con i driver esistenti di Silicium. Verificare GMU, ring, fence e arresto del driver A618 prima di esporre Metal.
2. Eseguire `/redwood/bin/metal_test davinci-gpu`. Deve aprire HakiosGPU e leggere `0x06010800`. Questo passaggio usa solo GET_PARAM.
3. Verificare una submit Freedreno con readback, quindi eseguire `/redwood/bin/metal_test render` con il plug-in Metal attivo e correlare il readback al log GPU della stessa sessione.

## Build sperimentale

Il branch include il backend XNU SM7150. Per la prova del kernel, usare `gpu=1 davinci_gpu=1` in un avvio in RAM e fornire in `fw-gpu/` il firmware OEM della propria Adreno 618. Il backend importa la sequenza del Pixel 4a e deve essere misurato su davinci. Il backend Metal V24 descritto sopra richiede ancora l'integrazione con il trasporto GPU di davinci.

### Collaudo automatico in RAM

Con il toolchain e gli input iOS 16.5 configurati, preparare `fw-gpu/` con `a618_gmu.bin`, `a630_sqe.fw`, `a615_zap.mdt` e i segmenti OEM `a615_zap.bNN` del proprio telefono. Il profilo abilita la GPU nel processo di test e lascia al compositore il suo percorso normale.

```bash
bash devices/davinci/build.sh gpu-images
mkdir -p out/davinci
cat userland/flashboot.apfs userland/system.apfs > out/davinci/gpu-resident.apfs
# Con il loader davinci già avviato:
./xl ramdisk out/davinci/gpu-resident.apfs
bash devices/davinci/build.sh gpu-run
```

Il log mostra in ordine il chip ID esposto da HakiosGPU, il risultato del triangolo OpenGL ES offscreen e il risultato della prova Metal. OpenGL ES passa solo con un renderer Adreno 618, zero errori GL e campioni attesi per sfondo e triangolo. Sul branch attuale la prova Metal serve a rilevare l'assenza del plug-in o a collaudarlo quando verrà integrato.

Per aggiungere anche la prova del compilatore shader, usare `bash devices/davinci/build.sh gpu-air-images` per costruire l'immagine. Il profilo usa il traduttore AIR → NIR già presente nel progetto e chiede a Gallium/freedreno di compilare ed eseguire `clearFragment01` dalla libreria iOS locale. Verificare che il log `air_run` riporti Adreno 618/FD618 e il risultato del readback descritto in `userland/rc.jobs.air`. Questo esercita il percorso degli shader AIR e il test Metal successivo verifica separatamente la disponibilità dell'API.
