# AYANEO Flip KB — Bazzite setup runbook

Device: AYANEO FLIP KB, Ryzen 7 8840U (Zen 4, fTPM), 12 GB RAM, 512 GB NVMe.
OS: Bazzite Deck GNOME 45 (`bazzite-deck-gnome:stable`), LUKS2 + btrfs root, SELinux enforcing.
Hostname `phillipa`, `192.168.4.57` on home LAN.

## Resume here (status as of 2026-12-22)

Open threads:
1. **Charging flaps while running** (§8): unresolved, every Linux-side factor tested is ruled out.
   See "Not yet tried" and "Cross-check" (cheapest next: confirm no `ucsi_acpi`, then EC register
   dump during flapping). Windows charging behaviour is unknown (only answerable via a Windows To
Go stick). First, confirm the last test fully restored state (device was offline when
   this was written; a reboot also resets everything those tests touched):
   ```sh
   ssh pete@<ip> 'cat /sys/devices/system/cpu/cpu*/cpuidle/state*/disable | sort | uniq -c; \
     cat /sys/module/pcie_aspm/parameters/policy; ls /sys/bus/pci/drivers/thunderbolt | grep -c 0000; \
     lsmod | grep -c ^ayaneo_ec; systemctl is-active powerstation'
   # expect: all 0s; [default]; 2; 1; active
   ```
2. **Audio crackle at Steam start** (§6): headroom 2048 + pulse min quantum 1024 applied but
   **not yet verified** after a reboot. Check `pw-top -b -n 2 | grep alsa_output` ERR column
   (was 22 → 5 with headroom 1024).
3. Optional: steamos-manager sets 35/40/50 W limits on every AC change (§8 note) — consider lower.

Device-side leftovers in `~` on the handheld: `setup-hibernate.sh`, `tune-hibernate.sh`, `diag.sh`,
`slim-initramfs.sh`, `test-charging*.sh`, `fnkeys/` (copies of files in this dir; safe to delete).

Scripts referenced below live alongside this README. Copy to the device with
`scp *.sh pete@<ip>:~/` and run privileged steps from a **real terminal**
with `ssh -t pete@<ip> 'sudo ~/<script>'` (sudo needs a TTY for the password).

---

## 1. SSH: key-only login

Prereq: keys already in `~/.ssh/authorized_keys` (laptop `pete@fion`, phone Termux).

sshd uses the *first* value it reads, so a `10-` drop-in beats Fedora's `50-redhat.conf`:

```sh
ssh -t pete@<ip> 'printf "PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n" \
  | sudo tee /etc/ssh/sshd_config.d/10-key-only.conf && sudo sshd -t && sudo systemctl reload sshd'
```

Verify from another machine (must be refused, no password prompt):

```sh
ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive pete@<ip> true
# -> Permission denied (publickey,gssapi-keyex,gssapi-with-mic)
```

## 2. Secure Boot (prerequisite for meaningful TPM unlock)

**Gotcha:** the BIOS toggle said "Enabled" but the firmware key store was empty
(no PK/KEK/db) → *Setup Mode* → Secure Boot **not enforced**. Check:

```sh
mokutil --sb-state            # want "SecureBoot enabled", not "Setup Mode"
```

Fix:
1. `ujust enroll-secure-boot-key` (enrolls the ublue MOK; confirm at the blue MOK screen on reboot).
2. Reboot to firmware: `sudo systemctl reboot --firmware-setup`.
3. Security → Secure Boot → **Restore Factory Keys**; Secure Boot Enabled, mode Standard. Save.
4. Verify `SecureBoot=1`, `SetupMode=0`.

**Then update the Secure Boot certs** (factory db only has the expired MS 2011 UEFI CA;
`bootloader-update.service` refuses to update shim until the 2023 CA is present):

```sh
ssh -t pete@<ip> 'sudo fwupdmgr refresh --force && sudo fwupdmgr update'   # on AC power; reboots
```

Expect KEK CA → 2023, UEFI CA → 2023, dbx updated. Afterwards `systemctl status bootloader-update` is clean.

> Do this **before** TPM enrollment — db/KEK/dbx changes alter PCR 7 and break TPM unlock.

## 3. TPM2 LUKS auto-unlock

Threat model: ordinary thieves only, so TPM-only (no PIN) with Secure Boot on.
(fTPM on Zen is theoretically vulnerable to faulTPM-style lab attacks; a PIN only
helps against that if it is a long passphrase.)

```sh
ssh -t pete@<ip> ujust setup-luks-tpm-unlock    # y, PIN: n, then the LUKS passphrase
```

Binds to PCR 7+14 (Secure Boot state + MOK list). Kernel updates don't break it;
**BIOS updates, Secure Boot key/db changes, or MOK changes do** — the passphrase
prompt comes back; re-run the command above.

Notes:
- Boot log shows `Esys_Unseal ... ErrorCode (0x00000128)` (TPM_RC_PCR_CHANGED) on the
  first attempt every boot; systemd-cryptsetup retries and succeeds. Costs ~2.5 s.
- The ujust script's initramfs-check logic looks inverted, but Bazzite's stock
  initramfs already contains `tpm2-tss`, so it works anyway.

## 4. Lid close → hibernate (suspend is broken on this firmware)

**Why not suspend:** the ACPI tables expose no LPS0 device (`PNP0D80`) and no AMD PMC
(`AMDI0007/8`), and there's no S3. `s2idle` works at the CPU level but the EC is
never told, so **fan and screen stay on**. amdgpu logs "BIOS has not been configured
for suspend-to-idle". The BIOS has no relevant settings. Only fix would be a newer BIOS.

Setup (`setup-hibernate.sh`):
- btrfs subvolume `/var/swap`, 16 GB swapfile via `btrfs filesystem mkswapfile`
- SELinux: `semanage fcontext -a -t swapfile_t "/var/swap(/.*)?"` + `restorecon`
- `/etc/fstab`: `/var/swap/swapfile none swap defaults,pri=0,nofail 0 0` (zram stays pri 100)
- `/etc/systemd/logind.conf.d/60-lid-hibernate.conf`:
  `HandleLidSwitch=hibernate`, `HandleLidSwitchExternalPower=hibernate`, `HandleLidSwitchDocked=ignore`
  (`systemctl reload systemd-logind` — no logout)

```sh
ssh -t pete@<ip> 'sudo ~/setup-hibernate.sh'
```

**Gotcha — resume via EFI var doesn't work on Bazzite:** systemd's `HibernateLocation`
path refuses with *"system identifier doesn't match currently running system"*, so
it boots fresh. Use explicit kargs instead (then reboot once):

```sh
ssh -t pete@<ip> 'off=$(sudo btrfs inspect-internal map-swapfile -r /var/swap/swapfile) && \
  sudo rpm-ostree kargs --append=resume=UUID=<btrfs-fs-uuid> --append=resume_offset=$off'
```

btrfs FS UUID = `findmnt -no UUID /sysroot` (was `724c5d87-d492-479d-a615-0e69711cd7a0`,
offset `43263232`). **If the swapfile is ever recreated, the offset changes** — update the karg.

Test with the lid open first: `systemctl hibernate`, power on, confirm same session
(`journalctl --list-boots` shows no new boot; log says *"System returned from sleep operation 'hibernate'"*).

Harmless noise: SELinux AVC denials from `systemd-hibernate-clear` on efivars.

## 5. Faster resume

Resume ≈ firmware 6 s + GRUB ~5 s + kernel 1 s + initrd ~8 s + image load.

**Smaller image + lz4** (`tune-hibernate.sh`) → `/etc/tmpfiles.d/hibernate-tuning.conf`:

```
w /sys/power/image_size - - - - 0
w /sys/module/hibernate/parameters/compressor - - - - lz4
```

Image dropped 5.1 GB → 1.7 GB. lz4 is built in (`CONFIG_CRYPTO_LZ4=y`); the image header
records the algorithm so no karg is needed.

**Hide GRUB menu** (saves 1 s). `ujust configure-grub hide` is broken (its helper runs
`mount` without sudo), so do it by hand:

```sh
ssh -t pete@<ip> 'sudo mount -o remount,rw /boot && { sudo grub2-editenv - set menu_auto_hide=2; \
  sudo mount -o remount,ro /boot; } && sudo grub2-editenv - list'
```

Menu still appears after a failed boot; hold **Esc** at boot to force it.

**Slim initramfs** (`slim-initramfs.sh`). Stock image is 254 MB compressed /
518 MB unpacked, ~100 MB of it NVIDIA GSP firmware (pulled in by nouveau) plus Intel GPU,
enterprise SCSI/RAID and XFS/OCFS2/CIFS drivers. The script writes
`/etc/dracut.conf.d/90-ayaneo-slim.conf` (`omit_drivers+=...`), runs
`rpm-ostree initramfs --enable`, then verifies the *staged* image contains nvme, dm-crypt,
btrfs, amdgpu + firmware, tpm_crb, libtss2, systemd-cryptsetup, ostree-prepare-root and
systemd-hibernate-resume. If anything is missing, it discards the deployment and reverts.

```sh
ssh -t pete@<ip> 'sudo ~/slim-initramfs.sh'   # then reboot
```

Result: 254 MB → 135 MB, GRUB loader 5.3 s → 3.7 s. Cost: every OS update now rebuilds
the initramfs locally (slower updates). Undo: `sudo rpm-ostree initramfs --disable`.
(Full `hostonly` would be smaller but is riskier under rpm-ostree; not attempted.)

Gotcha for scripting: ostree deployment files all have mtime 0 — find the staged
deployment via `rpm-ostree status --json` (`staged: true`, `checksum.serial`), not `ls -t`.

**TPM unseal** already uses the persistent SRK (`tpm2-srk: true`, handle 0x81000001);
each unseal takes ~2 s on this fTPM and the first attempt hits `0x128` (PCR_CHANGED)
every boot. Cause not investigated (low payoff).

## 6. Audio crackle at Steam startup

Symptom: a few seconds of crackling as Steam/Gaming Mode starts, fine afterwards.
Cause: **PipeWire xruns** — Steam/OGUI request 512-sample quanta and the CPU is busy during
session startup (`pw-top` showed ERR=9 on the speaker sink within a minute of boot).

Fix (user-level, no sudo) — `~/.config/pipewire/pipewire.conf.d/10-ayaneo-min-quantum.conf`:

```
context.properties = {
    default.clock.min-quantum = 1024
}
```

Live without restart: `pw-metadata -n settings 0 clock.min-quantum 1024`.

That reduced but didn't eliminate it (ERR=22, all within the first minute, then flat; PipeWire
data-loops *do* get RT prio 20 via rtkit). Next: the speaker sink had `api.alsa.headroom = 0`.
`~/.config/wireplumber/wireplumber.conf.d/50-ayaneo-alsa-headroom.conf`:

```
monitor.alsa.rules = [
  {
    matches = [ { node.name = "~alsa_output.pci-0000_c4_00.6.*" } ]
    actions = { update-props = { api.alsa.headroom = 2048 } }
  }
]
```

Applies on next WirePlumber start (reboot). Verify: `pw-cli info alsa_output.pci-0000_c4_00.6.analog-stereo | grep headroom`.
Headroom 1024 took xruns 22 → 5; raised to 2048.

Also floor pulse clients (Steam) — `~/.config/pipewire/pipewire-pulse.conf.d/10-ayaneo-min-quantum.conf`:

```
pulse.properties = {
    pulse.min.req     = 1024/48000
    pulse.min.quantum = 1024/48000
}
```
Check: `pw-top -b -n 2 | grep alsa_output` — ERR column should stay flat after boot.

Hardware notes: Realtek ALC269VC codec (card 1) + two Awinic aw87xxx amps on I²C
(0x58, 0x5B). The 0x5B amp logs one `i2c_write ... error=-121` at probe; speakers work
anyway. `snd_hda_intel power_save=1` (codec sleeps after 1 s idle) was the first suspect
but the xrun counter pointed elsewhere.

Diagnostics: `ssh -t pete@<ip> 'sudo ~/diag.sh'` (`diag.sh`, read-only).

## 7. Mute / brightness keys in Gaming Mode

Symptom: Fn mute and brightness ± do nothing in Gaming Mode; volume ± works.
Cause: the keyboard is fine. The SiGma keyboard's consumer interface (`event6`,
`usb-…-3/input1`) sends `KEY_MUTE`, `KEY_BRIGHTNESSDOWN` and `KEY_BRIGHTNESSUP` correctly, but
Steam only implements keys a Steam Deck has (volume yes, mute/brightness no). That device isn't
routed through InputPlumber.

Check codes: `ssh -t pete@<ip> 'sudo libinput debug-events --show-keycodes | grep KEYBOARD_KEY'`.

Fix: `ayaneo-fnkeys.py` + `ayaneo-fnkeys.service`, installed by `install-fnkeys.sh`
(copy all three to the device, then `ssh -t pete@<ip> 'sudo ~/fnkeys/install-fnkeys.sh'`):
- root system service; reads the keyboard with python-evdev **without grabbing**, so Steam still
  gets everything else;
- only acts while `gamescope-wl` is running (Desktop Mode → GNOME handles the keys, no double mute);
- mute: `runuser -u <gamescope user> -- wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle`;
- brightness: writes `/sys/class/backlight/amdgpu_bl1` directly, 16 steps, floor 2%, autorepeat;
- rescans if the USB keyboard re-enumerates (e.g. after resume).

Limitations: no on-screen display; Steam's brightness slider doesn't show the new level until reopened.
Installed to `/usr/local/bin` (= `/var/usrlocal`, survives OS updates).

## 8. Charging flaps while running (unresolved — firmware)

Symptom: with the system running, USB-C charging connects for ~1 s, drops for ~5 s, repeats
(~10–17 dropouts per 2 min). Longer stretches (up to ~70 s) always end as battery charge power
ramps to **~22 W**. Happens with 45 W, 65 W and 100 W chargers. **Charges fine when powered off
and while sitting in the BIOS setup screen.**

Linux reports promptly (EC `ACAD online` → uevent → UPower in <1 s) but has no view of PD:
no `/sys/class/typec` (no UCSI). Hypothesis: PD negotiation fails while the OS runs, the port
falls back to basic USB-C power (~15 W), and the charger IC ramps past it → charger trips.

Ruled out (2026-12-21, `test-charging*.sh` in this dir — each restores state on exit):

| Suspect | Result |
|---|---|
| Manual TDP 25 W / load | flaps at idle with TDP control off |
| USB/USB4 PCI runtime PM (`power/control=on`) | no change |
| USB4 `thunderbolt` driver unbound (5 min) | no change (34 drops) |
| `ayaneo_ec` unloaded (fan-only on this model) | no change |
| `powerstation` stopped | no change |
| `amd_pmf` | loaded but not bound to any device |
| ACPI/EC event storm | no (~1 EC GPE per AC change) |
| Deep C-states off (POLL/C1 only), PCIe ASPM performance | no change / worse |

Note: on every AC↔battery change, steamos-manager → powerstation sets TDP 35 W / slow PPT 40 W /
fast PPT 50 W (`journalctl | grep powerstation`). Not the cause, but aggressive.

Next steps: BIOS/EC update from AYANEO (current `2.14_S20_KB`, 2024-07-06; re-run TPM enrollment
after), report upstream. Workaround: charge while off or hibernated (close the lid).

### Observation log (2026-12-21, chronological)

1. First noticed: charger took 2 attempts. ACAD stayed `online=0` for a 45 s replug window.
2. Live capture: AC came online and Linux reacted (uevent, `Charging`, UPower `OnBattery=false`)
   within 0.7 s of the EC flag. Linux is not the slow part; recognition delay of ~15–20 s is pre-OS.
3. Then dropped after ~3 s; reconnect ~30 s later at 19 W; dropped again at 22 W (21:41:56).
4. At the time a manual 25 W TDP was set in Steam. Theory "charger overloaded" → disproved:
   flaps at idle (load ~1.5) with TDP control disabled, on a 100 W charger too.
5. USB/USB4 PCI runtime PM forced `on` (6 controllers) → 6 drops / 2 min, longest-on 30 s,
   longest stretch ended at 22 W.
6. **Charges fine in BIOS setup screen** (system on, no Linux) and when powered off.
7. `test-charging.sh` (cumulative, 2 min each): baseline 13, −ayaneo_ec 17, −powerstation 17,
   −usb4 4 (looked promising: 49 s stretch).
8. `test-charging-usb4.sh`: routers PM off 13 drops/3 min (longest 73 s);
   **usb4 unbound 34 drops/5 min** → step 7's improvement was noise.
9. ACAD has a hwmon (`hwmon0`) but no readable attributes. BAT0: 45 Wh, cycle_count 0,
   `manufacturer=Amd Battery`, no `charge_control_*` / `charge_behaviour` (no charge-limit knobs).
   Temps ~39 °C during flapping (not thermal).
10. `test-charging-idle.sh`: C2/C3 disabled → 26 drops/3 min, longest-on 3 s.
    +ASPM performance → still flapping (aborted early; the script restores on exit).

Cycle shape is very regular: **AC=1 for ~1 s, AC=0 for ~5 s**, i.e. looks like a PD hard-reset /
retry loop rather than random contact loss.

### Not yet tried

- Non-PD 5 V USB-C charger (e.g. old phone brick): if it charges *stably but slowly* while running,
  supports the "PD negotiation fails → fallback overdrawn" theory.
- Minimum system draw while charging (brightness min, TDP 5 W, Wi-Fi off) — does it hold longer?
- Other USB-C port (if the Flip KB has two power-capable ports) — not confirmed which port was used.
- Desktop Mode (GNOME) vs Gaming Mode — all tests were in Gaming Mode.
- Live USB of another distro / Windows To Go to see if it's Bazzite-specific or any-OS-running.
- `acpidump` + decompile DSDT/SSDT and read the EC `_Qxx` handlers and `ACAD._PSR` for anything the
  OS is expected to call (e.g. a Windows-only WMI/`_DSM` that enables PD/fast charge).
- AYANEO BIOS/EC update; upstream report.

### Cross-check with a Claude.ai agent's suggestions (2026-12-22)

Key open question: **did it charge normally while running under Windows?** If yes, it's
"firmware + something Windows does that Linux doesn't" → OS-side fix is plausible.
**Unknown and unknowable from history** (Windows was wiped before anyone checked). Only way to
answer: a Windows To Go stick (Rufus), which would also enable the EC register diff in item 3.

1. *Feedback loop (AC → TDP up → overload → drop → TDP down…)*: **ruled out.** HHD,
   power-profiles-daemon and tuned are inactive; stopping powerstation didn't help; flaps at idle.
   Decisive: journal timing at 22:29 — `ac.target` 10.21 → `battery.target` **11.24** → TDP set
   **11.28**. The TDP change follows the drop, so it can't cause it.
2. *UCSI (`ucsi_acpi`)*: almost certainly not present — no `/sys/class/typec`. **TODO:** confirm
   `lsmod | grep -i ucsi` (if loaded, try `modprobe.blacklist=ucsi_acpi` for one boot).
3. *EC register diff Windows vs Linux*: not done (needs Windows To Go via Rufus). **Linux-only
   half-step TODO:** `sudo modprobe ec_sys` (read-only) and dump
   `/sys/kernel/debug/ec/ec0/io` every ~0.5 s during flapping; diff to find bytes that toggle with
   the ~6 s cycle (charger state / input current limit).
4. *ACPI `_Qxx` trace*: GPE 0x0B counted (~1 per AC change) but handlers not identified.
   **TODO:** `acpidump` → `iasl -d`, find EC `_Qxx` methods + `ACAD._PSR`; trace with ACPI debug
   (`acpi.debug_layer`/`debug_level` or dynamic debug) during a flap. Bad handler → SSDT override.
5. *EC firmware RE*: Pete has `EC_AF01_V8_7_0_0_29F.bin` (likely ITE, 8051-family). Read-only
   analysis in Ghidra is fine; **don't reflash** (brick risk, SPI clip needed for recovery).

Watch it live:

```sh
ssh pete@<ip> 'prev=; while :; do s="AC=$(cat /sys/class/power_supply/ACAD/online) $(cat /sys/class/power_supply/BAT0/status)"; \
  [ "$s" != "$prev" ] && echo "$(date +%T) $s"; prev=$s; sleep 0.5; done'
```

## Handy checks

```sh
mokutil --sb-state
for v in SecureBoot SetupMode; do od -An -t u1 -j4 /sys/firmware/efi/efivars/$v-*; done
journalctl -b -o short-monotonic | grep -E "cryptsetup@|Unseal"     # TPM unlock
journalctl -b | grep -E "Lid (closed|opened)|sleep operation"        # lid/hibernate
swapon --show; cat /sys/power/image_size /sys/module/hibernate/parameters/compressor
systemd-analyze                                                      # boot stage timings
```
