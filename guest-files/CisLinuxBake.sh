#!/bin/bash
# CisLinuxBake.sh - what New-Vhdx.ps1 runs in the bake VM around the CIS bundle (hv-cis).
#
# The bundle hardens and checks; it does not know how it got into the guest, who reads its
# report, or who switches the VM off. On Hyper-V that is: in on the seed disk (the FAT disk
# cloud-init reads, label CIDATA), out the same way, and a serial port for what a person
# reads along.
#
#   install          bootcmd, from the mounted seed: the bundle into /usr/local/lib/hv-cis
#   prepare          runcmd, first, Level 2: the root stops growing, lvm2, the layout marker
#   harden           runcmd, last: hv-cis fix, the second-boot units, then cloud-init powers off
#   collect          second boot, after the bundle's check and seal: report and GRUB password
#                    onto the seed disk, the bake report to the serial port, power off
#
# The bake is two boots. The host starts the second one itself - after growing the disk for
# Level 2's volumes, which have to be made before the filesystems mount.
set -u
LIB=/usr/local/lib/hv-cis
STATE=/etc/hv-cis
SELF=$LIB/hyperv-bake.sh
REPORT=/run/hv-bake.report
# The root partition of a Level 2 gold; the rest of the disk becomes the volumes (layout.sh).
ROOT_GB=12
LEVEL=$(cat "$STATE/level" 2>/dev/null || echo 1)

# cmd_*: a function called install would shadow install(1), which harden uses.
cmd_install() {
    [ -x "$LIB/hv-cis" ] && return 0
    local seed
    seed=$(dirname "$0")
    rm -rf "$LIB"
    cp -r "$seed/hv-cis" "$LIB" || { echo "BAKE-CIS-BUNDLE-FAILED"; return 1; }
    cp "$seed/hv-cis-bake.sh" "$SELF"
    cp "$seed/hv-cis-generalize.sh" "$LIB/generalize.sh"
    # A FAT disk has no owners and no modes.
    chown -R root:root "$LIB"
    find "$LIB" -type d -exec chmod 0755 {} +
    find "$LIB" -type f -exec chmod 0644 {} +
    chmod 0755 "$LIB/hv-cis" "$LIB/layout.sh"
    chmod 0700 "$SELF" "$LIB/generalize.sh"
    ln -sf "$LIB/hv-cis" /usr/local/sbin/hv-cis
    mkdir -p "$STATE"
    chmod 0700 "$STATE"
    mv "$LIB/level" "$LIB/exceptions" "$STATE/"
    echo "BAKE-CIS-BUNDLE $(ls "$LIB"/*/bench.conf | wc -l) benchmark"
}

cmd_prepare() {
    [ "$LEVEL" = 2 ] || return 0
    # KIWI-built images (openSUSE Leap) grow the root to the whole disk in the initramfs at
    # every boot: left out of the initramfs, before the host grows the disk.
    if [ -d /usr/lib/dracut/modules.d/55kiwi-repart ]; then
        printf 'omit_dracutmodules+=" kiwi-repart "\n' > /etc/dracut.conf.d/99-hv-cis-no-repart.conf \
            && dracut -f --regenerate-all >/dev/null 2>&1 && echo BAKE-KIWI-REPART-OFF
    fi
    # cloud-init's growpart (and Debian's initramfs growroot) took the root to this boot's
    # ROOT_GB disk; from here on it stays. lvm2 now, while there is a network.
    touch /etc/growroot-disabled
    if ! { command -v pvcreate >/dev/null && command -v mkfs.ext4 >/dev/null; }; then
        if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get install -y -q lvm2
        elif command -v zypper >/dev/null; then zypper -n -q install --no-recommends lvm2 e2fsprogs
        else dnf -y -q install lvm2 e2fsprogs
        fi >/dev/null 2>&1
    fi
    echo "ROOT_GB=$ROOT_GB" > "$STATE/layout.wanted"
    echo BAKE-CIS-LAYOUT-WANTED
}

cmd_harden() {
    local shown='^(CIS-FIX-(FAILED|DONE)|  [|] )' again units
    # shellcheck disable=SC1091
    . /etc/os-release
    # Level 2 takes squashfs away: snaps could no longer mount.
    if [ "$LEVEL" = 2 ] && [ "$ID" = ubuntu ]; then
        if dpkg -s snapd >/dev/null 2>&1; then
            DEBIAN_FRONTEND=noninteractive apt-get purge -y -q snapd >/dev/null 2>&1 && echo BAKE-CIS-SNAPD-PURGED || echo BAKE-CIS-SNAPD-KEPT
        fi
        sed -i -E 's#:/snap/bin##g' /etc/environment
    fi
    hv-cis fix --level "$LEVEL" --exceptions "$STATE/exceptions" | tee "$STATE/fix.log" | grep -E "$shown"
    # Later fixes install packages (auditd, aide, ufw...) that can pull in what chapter 2
    # removed, bring SUID programs the privileged-commands audit rule does not list yet, or
    # (ufw on Debian) bring their own sysctl file over chapter 3's: those rules once more.
    again=$(hv-cis list | awk -F'\t' '$1 ~ /^2\./ || $1 ~ /^3\.3\./ || $5 == "audit-use-of-suid-sgid-programs" { print $1 }' | paste -sd,)
    hv-cis fix --level "$LEVEL" --exceptions "$STATE/exceptions" --only "$again" \
        | sed 's/^CIS-FIX-DONE/CIS-FIX-DONE second pass,/' | tee -a "$STATE/fix.log" | grep -E "$shown"
    # The GRUB password in clear exists in /run only; across the reboot it waits in /root.
    [ -f /run/hv-cis/grub-password ] && install -m 0600 /run/hv-cis/grub-password /root/.hv-cis-grub-password

    # The second boot: the bundle's own units check the hardened system and seal the gold.
    # Some images start a unit enabled now in this very boot; they compare the boot id.
    cat /proc/sys/kernel/random/boot_id > "$STATE/boot1.id"
    units=hv-cis-finish.service
    [ "$LEVEL" = 2 ] && units="$units hv-cis-layout.service"
    install -m 0644 "$LIB"/bake/*.service "$LIB"/units/*.service /etc/systemd/system/
    # ExecStopPost: whether the check and the seal worked or not, the host gets what there
    # is and the VM goes off - a bake that hangs tells nobody anything.
    mkdir -p /etc/systemd/system/hv-cis-finish.service.d
    printf '[Service]\nExecStopPost=/bin/bash %s collect\n' "$SELF" > /etc/systemd/system/hv-cis-finish.service.d/10-hyperv.conf
    # shellcheck disable=SC2086
    systemctl daemon-reload && systemctl enable $units >/dev/null 2>&1
    # This boot reported on the serial port as it went; the second boot's report starts here.
    echo "BAKE-CIS-FIRST-BOOT level $LEVEL done" > "$STATE/boot1.report"
    sync
    echo BAKE-CIS-REBOOT
}

cmd_collect() {
    # Not in the first boot, where the unit only looked at the boot id and left.
    [ -f "$STATE/boot1.id" ] && return 0
    local seed=/run/hv-seed
    mkdir -p "$seed"
    if mount /dev/disk/by-label/CIDATA "$seed" 2>/dev/null; then
        cp /run/hv-cis/report.json "$seed/cis-report.json" 2>/dev/null
        cp /run/hv-cis/grub-password "$seed/cis-grub-password" 2>/dev/null
        sync
        umount "$seed"
    else
        echo "BAKE-CIS-SEED-FAILED the seed disk did not mount - no report for the host" >> "$REPORT"
    fi
    cat "$REPORT" > /dev/ttyS0 2>/dev/null
    rm -rf /etc/systemd/system/hv-cis-finish.service.d
    rm -f "$SELF"
    sync
    systemctl poweroff --no-block
}

case ${1:-} in
    install) cmd_install ;;
    prepare) cmd_prepare ;;
    harden) cmd_harden ;;
    collect) cmd_collect ;;
    *) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
