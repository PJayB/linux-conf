# OMV Pi — NAS runbook

Device: Raspberry Pi 4 Model B Rev 1.2, SD card root (59 GB), one LUKS-encrypted data drive (7.3 TB, ext4).
OS: Raspbian 11 (bullseye), OpenMediaVault 6.9.16, omv-extras 6.3.6, flashmemory plugin 6.2.
Hostname `pi` (`ssh pi`). sudo needs a password, so run privileged steps from a real terminal.

## Status as of 2026-12-31

- **Mail bounce loop** (§2): fixed and verified.
- **Log size limits** (§3): applied.
- **Open: expired omv-extras signing key** (§4). Causes a daily `CRON-APT error` email.
- **Open: Zoho rejects some mail** (§4). Rejected mail is now dropped instead of looping.

After a rebuild, reapply §2 "Permanent fix" and §3.

---

## 1. Things to know

**`/var/log` is a RAM disk.** The flashmemory plugin uses folder2ram to keep these on tmpfs and spare
the SD card: `/var/log`, `/var/tmp`, `/var/spool`, `/var/cache/samba`, `/var/lib/monit`,
`/var/lib/rrdcached`, `/var/lib/openmediavault/rrd`. Each is capped at 1.9 GB, so "no space left on
device" can happen while the SD card is nearly empty. Check them all with `df -h`. The on-disk copies
are under `/var/folder2ram/`.

**OMV generates the Postfix config.** Direct edits to `/etc/postfix/main.cf` and its generated maps get
overwritten. Change settings with `omv-env`, then redeploy (§2). The templates are in
`/srv/salt/omv/deploy/postfix/`.

**Outgoing mail** goes through Zoho (`smtppro.zoho.eu:587`). OMV rewrites every sender to the
notification address set in its web UI, shown below as `<sender>`.

## 2. Mail bounce loop fills `/var/log`

**Symptoms:** cron mail saying "no space left on device", `/var/log` at 100%, `logrotate.service` failed,
and `mail.log` repeating this about every 1.3 s:

```
status=bounced (... 550 5.7.1 Sender is not allowed to relay emails ...)
sender non-delivery notification: <next queue id>
```

**Cause:** bounces have an empty sender so that they can't bounce again. OMV's default sender rule
(`/.+/ <sender>`) also rewrites empty senders. When Zoho rejects a bounce, Postfix then sends
another bounce to `<sender>`, which is rejected too, and so on. In Dec 2026 one rejected cron email
led to 428,898 bounces in a week.

### Emergency cleanup

```sh
sudo postqueue -p          # check for anything worth keeping
sudo systemctl stop postfix
sudo postsuper -d ALL      # deletes ALL queued mail
sudo du -xah /var/log | sort -rh | head -20
sudo journalctl --rotate && sudo journalctl --vacuum-size=100M
```

Delete the largest rotated mail logs from the `du` list. `mail.log.1` and `mail.info.1` hold the same
entries, which are also in `syslog.1`. Then:

```sh
sudo systemctl restart rsyslog
sudo systemctl start logrotate
df -h /var/log
```

Leave Postfix stopped until the permanent fix is in place.

### Permanent fix

Replace `<sender>` with the notification address. If that address changes in the OMV web UI, update
this file too, because OMV doesn't manage it.

```sh
sudo tee /etc/postfix/sender_canonical_local >/dev/null <<'EOF'
if !/^MAILER-DAEMON@/
/^[^"@]+@.+/ <sender>
endif
EOF

sudo omv-env set OMV_POSTFIX_MAIN_SENDER_CANONICAL_MAPS /etc/postfix/sender_canonical_local
sudo omv-salt stage run prepare
sudo omv-salt deploy run postfix     # also starts Postfix
sudo postconf sender_canonical_maps
# expect: sender_canonical_maps = regexp:/etc/postfix/sender_canonical_local
```

It's a `regexp:` map, so it doesn't need `postmap`.

### Verify

Send a message with an empty sender, like a real bounce:

```sh
printf 'Subject: null sender test\n\ntest\n' | sudo sendmail -f '' root
sleep 10
sudo tail -n 20 /var/log/mail.log
sudo postqueue -p
```

- **Fixed:** the `qmgr` line shows `from=<>`, no "non-delivery notification" follows, and the queue is
  empty. Zoho rejecting the test message is expected.
- **Not fixed:** `qmgr` shows `from=<<sender>>`. Stop Postfix before the loop builds up.

Verified 2026-12-31: Zoho rejected the test message, and Postfix dropped it without a new bounce.

## 3. Log size limits

A safety net in case something else floods the logs.

```sh
# Journal: 200 MB maximum
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=200M\n' | sudo tee /etc/systemd/journald.conf.d/size.conf
sudo systemctl restart systemd-journald

# syslog, mail.log etc.: rotate early once over 50 MB. Run once only.
sudo sed -i 's/^\tweekly$/\tweekly\n\tmaxsize 50M/' /etc/logrotate.d/rsyslog
sudo logrotate -d /etc/logrotate.conf 2>&1 | grep -i error   # expect no output
```

logrotate runs once a day, so a fast enough flood can still fill the disk between runs.

## 4. Known issues

**Expired omv-extras signing key.** `cron-apt` fails every day, and updates from this repo are blocked:

```
EXPKEYSIG 326A835E697B890A openmediavault plugin developers <plugins@omv-extras.org>
The repository '... openmediavault-plugin-developers.github.io/packages/debian shaitan InRelease' is not signed.
```

Not fixed yet. The last error is in `/var/log/cron-apt/lastfullmessage`.

**Zoho rejects some mail** with `550 5.7.1 Sender is not allowed to relay emails`. The known case is
output from `cron.hourly` on 2026-12-20. `cron-apt`, monitoring and login alerts were delivered.
Cause unknown. Since the §2 fix, nothing reports a rejected message, so check for them:

```sh
sudo grep status=bounced /var/log/mail.log
```
