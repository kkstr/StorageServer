# StorageServer

The shared drive at k's home, container 112 on Proxmox: what it is, how it is made, and how to make it again. The cluster around it is in
[ServerDocumentation](https://github.com/kkstr/ServerDocumentation). **No passwords and none of the files belong in here.**

It is for photos and ordinary files (k, 2026-12-25). **CAD files stay in PDMLite** (k), where they have versions and
check-out. k chose a container with Samba and 500 GB. The other settings are Claude's proposal.

| | |
| --- | --- |
| Where | Container 112, `nas`, on `pve`. Debian 13, without rights on the node, 2 threads, 1 GB memory, 8 GB disk |
| Files | 500 GB on a volume of its own, `/srv/files` inside. It only takes what is used from `pve`, and gives it back after deleting |
| 4 TB disk | Bulk storage for moving large data (k, 2026-12-25): a single SATA disk in `pve`, connected at `/mnt/bulk` there and `/srv/bulk` inside. It came with files on it, so it keeps its Windows format (NTFS) and is never formatted. **It has no RAID** |
| Address | `192.168.0.15`, set in the container. Network card `BC:24:11:5A:0E:15`, the same after a rebuild. Reserved on the modem by k on 2026-12-25 |
| In Windows | `\\nas\krist`, `\\nas\shared`, `\\nas\bulk` and `\\nas\bulk-shared` |
| On Apple devices | `smb://nas.local`. Not tried |
| Folders | `krist` only for k, `shared` for everyone with a password, `bulk` only for k, because of the files that are on it, and `bulk-shared` for everyone: the folder `Shared` on the same disk (k, 2026-12-25) |
| Shared login | `shared`, for everyone else at home (k, 2026-12-25). It opens only `shared` and `bulk-shared`, where it can also change and delete |
| Who gets in | Only from home, only with a password. Nobody logs in to the container itself, and it has no SSH |
| Deleted files | Go to `Deleted files` in the same folder, for 30 days. **What is overwritten isn't kept** |
| Protocol | SMB 3 or newer. The files aren't encrypted on the disk |
| Way in | On `pve`: `pct enter 112` |
| Watched | [`pve`](https://github.com/kkstr/VaultServer/blob/main/monitor/README.md) reports when it stops or a disk is 85% full. [The Pi](https://github.com/kkstr/VaultAssist/blob/main/gatus/README.md) checks port 445 |

There is no second copy of these files. RAID covers a failed drive, nothing else, and not the 4 TB disk: if that one fails, what is on it is gone.

## The 4 TB disk

- **Without it, the rest should work:** `pve` and `nas` start, and `bulk` is an empty folder that nothing can be written to. Only tried with stand-ins.
- **Deleted files** stay in its own `Deleted files` for 30 days and take up space until then. To get it back sooner, delete them there too.
- **Don't drag a folder into `Deleted files` by hand** to delete it. Files in it that haven't changed for 30 days go for good the next night. The normal
  delete is right.
- **To take it out:** turn `pve` off first. It can be read in any Windows PC.
- The protection of the container is lifted for a moment when `create.sh` first adds the disk, because Proxmox refuses that otherwise.

### If it doesn't connect, for example after a power cut

`nas` runs without it, `bulk` is then empty, and `pve` reports it to the Pi. **There is no second copy, so look first and repair last.**

Linux refuses to write on a Windows disk that is marked as not cleanly closed, which a power cut can leave behind. Reading it still works, and changes
nothing on it. On `pve`:

```bash
systemctl status mnt-bulk.mount --no-pager
journalctl -k -b --no-pager | grep -i ntfs3     # "volume is dirty" is that mark
lsblk -o NAME,SIZE,UUID                         # which drive it is, such as sdb
smartctl -H -A /dev/sdb
mkdir -p /mnt/look
mount -t ntfs3 -o ro,nodev,nosuid,noexec /dev/disk/by-uuid/BADCF170DCF12773 /mnt/look && ls /mnt/look
```

1. **Copy what matters somewhere else** while it can be read. What was written just before the power cut can be missing. Then `umount /mnt/look`.
2. **k decides about the repair.** Only Windows has a real one: turn `pve` off, put the disk in a Windows PC, and run `chkdsk X:` first, which only looks. `chkdsk X: /f`
   repairs, and writes to the disk. Then turn that PC off with `shutdown /s /t 0`, because its Fast Startup doesn't close the disk.
3. Back in `pve`, `create.sh --apply` connects it, and restarts `nas` once.

**Don't use** the mount option `force`, which its makers advise against, or `ntfsfix`, which is no `chkdsk`: it empties the disk's journal. If
`smartctl` reports a failing drive, copy first and don't repair. None of this has been tried here. It comes from the driver's source (Linux 6.17) and the manuals.

## Passwords

k types them, and keeps them in Dashlane. The same command changes one. From the main PC:

```bash
ssh -t root@192.168.0.10 pct exec 112 -- smbpasswd -a krist
```

The shared login has a password of its own:

```bash
ssh -t root@192.168.0.10 pct exec 112 -- smbpasswd -a shared
```

Windows uses one login per server at a time, so a PC signed in as `krist` opens `\\nas\shared` with that one.

**Another person with a private folder:** add the name to `people=` in [create.sh](create.sh), copy it to `pve`, run it with `--apply`, and set their password in the same way.

## Make it larger

It can grow while it runs, and not shrink. First see what is free on `pve` with `pvesm status`: its storage is shared with `vault`.

```bash
pct set 112 --protection 0 && pct resize 112 mp0 +100G; pct set 112 --protection 1
```

## Build it again

From a clone on the main PC, copy the two scripts to `pve`:

```bash
ssh root@192.168.0.10 mkdir -p StorageServer
scp create.sh test.sh root@192.168.0.10:StorageServer/
```

Then on `pve`. The same two steps bring a changed setting to the container, without touching the files:

```bash
bash StorageServer/create.sh             # checks, changes nothing
bash StorageServer/create.sh --apply     # about 3 minutes the first time
bash StorageServer/test.sh               # tries it over the network with a temporary person. Safe with files on it
```

Then the passwords. **Deleting the container also deletes the files,** which is why Proxmox refuses it (`protection: 1`). To keep them, make the
new container first and move the volume to it with `pct move-volume 112 mp0 --target-vmid NEW --target-volume mp0`. Not tried.

## What has been tried

GitHub runs [test/create.sh](test/create.sh), which tries `create.sh` and the nightly clean-up with stand-ins for Proxmox and the disk.

On 2026-12-25: everything in [test.sh](test.sh), a person's own private folder, a restart, and that 2 GB given up by deleting went back to `pve`.
The main PC finds it by name. From the main PC a file of 1 GB went to `bulk` and came back the same, at about 70 MB a second each way. An odd name, renaming and the recycle bin
work there too. **Not tried:** Explorer and a phone.
