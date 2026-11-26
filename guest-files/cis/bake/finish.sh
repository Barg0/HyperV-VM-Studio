#!/bin/bash
# finish.sh - the CIS bake's second boot (hv-cis-finish.service): the bake account goes,
# the check runs on the hardened and rebooted system, then the gold is generalized and the
# studio gets BAKE-OK. Runs once; the units remove themselves.
set -u
# Not in the first boot (an image may start the unit as soon as it is enabled): the next one.
[ "$(cat /proc/sys/kernel/random/boot_id)" = "$(cat /etc/hv-cis/boot1.id 2>/dev/null)" ] && exit 0
R=/run/hv-bake.report
LEVEL=$(cat /etc/hv-cis/level 2>/dev/null || echo 1)
# The first boot's report (kernel, packages, locales - its /run is gone), then its fix summary.
if [ -f /etc/hv-cis/boot1.report ]; then
    { cat /etc/hv-cis/boot1.report; cat "$R" 2>/dev/null; } > "$R.new" && mv "$R.new" "$R"
    rm -f /etc/hv-cis/boot1.report
else
    echo "BAKE-DIAG no first-boot report; /etc/hv-cis has: $(ls /etc/hv-cis | tr '\n' ' ')" >> "$R"
fi
rm -f /etc/hv-cis/boot1.id
grep -E '^CIS-FIX-(FAILED|DONE)' /etc/hv-cis/fix.log >> "$R" 2>/dev/null
rm -f /etc/hv-cis/fix.log
[ -f /etc/hv-cis/layout.failed ] && echo "BAKE-LAYOUT-FAILED $(cat /etc/hv-cis/layout.failed)" >> "$R"
# Level 2: what became of the layout unit - its state and its own output, for the bake log.
if [ -f /etc/hv-cis/layout.wanted ] && [ ! -f /etc/hv-cis/layout.done ]; then
    echo "BAKE-DIAG layout unit: $(systemctl show -p ActiveState,SubState,Result,ExecMainStatus,ConditionResult hv-cis-layout.service 2>&1 | tr '\n' ' ')" >> "$R"
    journalctl -b -u hv-cis-layout.service --no-pager -o cat 2>&1 | tail -n 15 | sed 's/^/BAKE-DIAG | /' >> "$R"
fi
echo "BAKE-CIS-CHECKING level $LEVEL" >> "$R"
# What the check must not see: the bake's own account and its NOPASSWD sudo.
userdel -f -r bake 2>/dev/null
rm -f /etc/sudoers.d/90-cloud-init-users
mkdir -p /run/hv-cis
chmod 0700 /run/hv-cis
# The GRUB password, kept on disk across the reboot only for the studio to collect.
if [ -f /root/.hv-cis-grub-password ]; then
    cp /root/.hv-cis-grub-password /run/hv-cis/grub-password
    shred -u /root/.hv-cis-grub-password 2>/dev/null || rm -f /root/.hv-cis-grub-password
fi
/usr/local/sbin/hv-cis check --level "$LEVEL" --exceptions /etc/hv-cis/exceptions \
    --json /run/hv-cis/report.json 2>/run/hv-cis/check.log | tee -a "$R"
# Once only: this unit and the layout one go; the gold's own first-boot units are switched on
# (they do nothing in the bake - they start with the clone).
systemctl disable hv-cis-finish.service hv-cis-layout.service >/dev/null 2>&1
systemctl enable hv-cis-aide-init.service >/dev/null 2>&1
[ -e /etc/hv-cis/layout.done ] && systemctl enable hv-cis-grow.service >/dev/null 2>&1
echo BAKE-CIS-SEALING >> "$R"
bash /usr/local/lib/hv-cis/generalize.sh
# The unit files last, with no systemctl call after them: every daemon-reload while this unit
# still runs reloads it, and a unit whose file is gone falls back to systemd's default start
# timeout (90 s) - a check that took longer was killed on the spot, before the gold was sealed.
rm -f /etc/systemd/system/hv-cis-finish.service /etc/systemd/system/hv-cis-layout.service
sync
echo BAKE-OK >> "$R"
