#!/bin/bash
# Build the davinci port against the shared baseline; no flashing or image deployment.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source devices/davinci/device.conf
export PLATFORM UEFI_TARGET UEFI_FD DTB PAYLOAD_BASE
# device.conf carries both; the shim and mkxnuimg.py take them from the environment.
if [ -n "${FD_BASE:-}" ] && [ -n "${FD_SIZE:-}" ]; then
    export FD_BASE FD_SIZE
fi
case ${1:-kernel} in
kernel)
    python3 tools/mk-ath10k.py
    WIFI_OBJECT="$ROOT/xnu-deps/build/ath10k/out/ath10k.o" ./xnu-build.sh -j"${JOBS:-8}"
    ;;
loader) ./xnuloader/build.sh ;;
images|wifi-images|gpu-images|gpu-air-images)
    jobs="$ROOT/devices/davinci/davinci.jobs"
    gl=1
    if [[ $1 == gpu-images || $1 == gpu-air-images ]]; then
        for name in a618_gmu.bin a630_sqe.fw a615_zap.mdt; do
            if [[ ! -s fw-gpu/$name ]]; then
                echo "Missing local davinci firmware: fw-gpu/$name" >&2
                exit 1
            fi
        done
        if [[ -n ${PREBUILT:-} ]] || ! command -v ld64 >/dev/null; then
            echo "GPU validation requires freshly built diagnostics; configure xnu-env.sh and clear PREBUILT" >&2
            exit 1
        fi
        jobs="$ROOT/devices/davinci/davinci-gpu.jobs"
        # Test the GPU from the demo process without assigning it to the compositor.
        gl=test
        export FLASHBOOT=prepared SYSTEM=1
        if [[ $1 == gpu-air-images ]]; then
            AIR=1 bash tools/mk-mesa.sh
            jobs="$ROOT/devices/davinci/davinci-gpu-air.jobs"
        fi
    fi
    if [[ $1 == wifi-images ]]; then
        : "${MPSS_FW:?Set MPSS_FW to the local davinci firmware directory}"
        : "${WIFI_BDF:?Set WIFI_BDF to the board file selected by this phone}"
        python3 devices/davinci/check-wifi-firmware.py --prepare "$MPSS_FW" "$WIFI_BDF"
        export FLASHBOOT=prepared SYSTEM=1
    fi
    GL="$gl" REST=1 QUIET=1 OSLOG= RC="$ROOT/userland/rc.launchd" \
    RC_JOBS="$jobs" userland/build.sh
    ;;
boot)
    mkdir -p out/davinci
    python3 xnuloader/mkpayload.py -o out/davinci/usb-payload.bin loader.efi=xnuloader/loader.efi --cmdline "platform=davinci" --usb
    python3 mkxnuimg.py -p out/davinci/usb-payload.bin -o out/davinci/boot.img
    ;;
gpu-run)
    export XL_SECS="${XL_SECS:-180}"
    export XL_CMDLINE="gic_timer_irq=19 cpus=8 gpu=1 davinci_gpu=1 wifi=0 modem=0 adsp=0 ufs=0 ufs_write=0 var_store=0 root_apfs=md0,c=1"
    ./xl run
    ;;
wifi-run)
    : "${WIFI_BDF:?Set WIFI_BDF to the board file used for wifi-images}"
    case $WIFI_BDF in
        bd_davinci.bin|bd_wlan.bin|bd_f10cn.bin|bd_f10gl.bin|bd_f11cn.bin|bd_f11gl.bin) ;;
        *) echo "Unsupported davinci board filename: $WIFI_BDF" >&2; exit 1 ;;
    esac
    export XL_SECS="${XL_SECS:-180}"
    export XL_CMDLINE="gic_timer_irq=19 cpus=8 gpu=0 touchscreen=1 buttons=1 modem=0 adsp=0 ufs=0 ufs_write=0 var_store=0 root_apfs=md0,c=1 wifi_step=15 wifi_lx=2 wifi_ba=1 wifi_wide=1 wifi_new=99 wifi_pause=0 wifi_ask=1 wifi_smmu=2 wifi_keep=1 wifi_wait=10 wifi_listen=15 wifi_bdf=$WIFI_BDF"
    ./xl run
    ;;
run) ./xl run ;;
*) echo "usage: $0 {kernel|loader|images|wifi-images|gpu-images|gpu-air-images|boot|run|wifi-run|gpu-run}" >&2; exit 2 ;;
esac
