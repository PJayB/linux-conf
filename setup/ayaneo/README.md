# AYANEO Flip KB — Bazzite setup runbook

Device: AYANEO FLIP KB, Ryzen 7 8840U (Zen 4, fTPM), 12 GB RAM, 512 GB NVMe.
OS: Bazzite Deck GNOME 45 (`bazzite-deck-gnome:stable`), LUKS2 + btrfs root, SELinux enforcing.
Hostname `phillipa`, `192.168.4.57` on home LAN.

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

## 8. Charging quirk (hardware, unresolved)

The USB-C charger takes ~15–20 s to be recognised, and with one charger/cable it dropped out
repeatedly (online a few seconds → battery → retry ~30 s later; only ~19–22 W at 13%).
Linux is **not** the delay: once the EC reports `ACAD online=1`, the uevent and UPower follow within
<1 s. There's no `/sys/class/typec` (no UCSI), so Linux has no control over PD negotiation.
A different power source charged stably. Suspect cable/charger/port.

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
