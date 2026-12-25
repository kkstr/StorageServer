#!/bin/bash
# Makes the Linux container that shares k's photos and files at home, on the Proxmox cluster, and checks it. It is safe to run
# twice: what is there stays, and only what is missing or different is done. Run it as root on pve:
#
#   bash create.sh            check only, changes nothing (the default)
#   bash create.sh --apply    make it, or bring its settings up to date
#
# It never deletes or shrinks anything, and never asks for a password: each person's is typed afterwards, see README.md.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C

id=112
name=nas
node=pve # Where a new one is made. pve2 has too little space.
address=192.168.0.15
gateway=192.168.0.1
card=BC:24:11:5A:0E:15 # Always the same made-up network card, so that the modem's reservation still fits after a rebuild.
template=debian-13-standard_13.6-1_amd64.tar.zst
size=500 # GB for the files, on a volume of its own. It can be made larger later, not smaller.
people=(krist) # Each gets a private folder. Add a name here, run this again, and set their password.
shared_login=shared # One login for everyone else at home (k, 2026-12-25). It only gets the folder "shared".
bulk=BADCF170DCF12773 # The 4 TB disk in pve for moving large data (k, 2026-12-25). It came with files on it, so it is never formatted.
bulk_owner=krist # The only one who gets to all of it, because of those files. Everyone else gets its folder "Shared" (k, 2026-12-25).
keep_deleted=30 # Days that deleted files stay in "Deleted files".

fail() { echo "refused: $*" >&2; exit 1; }
case "$#:$*" in
    0:) apply=no ;;
    1:--apply) apply=yes ;;
    *) echo "usage: create.sh [--apply]" >&2; exit 2 ;;
esac

problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
inside() { pct exec "$id" -- "$@"; }
exists() { pct config "$id" >/dev/null 2>&1; }
running() { [ "$(pct status "$id" 2>/dev/null)" = "status: running" ]; }
has() { pct config "$id" | grep -xE "$1" >/dev/null; } # LINE of its settings, as an expression
in_use() {
    ip neigh flush to "$1" dev vmbr0 2>/dev/null || true
    ping -c 2 -W 1 "$1" >/dev/null 2>&1 || ip neigh show to "$1" dev vmbr0 | grep lladdr >/dev/null
}
open() { timeout 3 bash -c "</dev/tcp/$address/$1"; }
silent() { ! open "$1"; }
installed() { inside sh -c 'command -v smbd && command -v wsdd2 && command -v avahi-daemon'; }

smb_conf() {
    cat <<'END'
# Written by StorageServer/create.sh. Change it there, because running that again replaces this file.
[global]
server string = Photos and files
server role = standalone server
security = user
map to guest = never
# Nobody without a password, and only from home.
restrict anonymous = 2
interfaces = lo eth0
bind interfaces only = yes
hosts allow = 127.0.0.1 192.168.0.0/24
server min protocol = SMB3_00
disable netbios = yes
smb ports = 445
load printers = no
disable spoolss = yes
usershare max shares = 0
logging = systemd
# Names and notes as Apple's devices expect them, and a recycle bin.
vfs objects = catia fruit streams_xattr recycle
fruit:metadata = stream
fruit:model = MacSamba
recycle:repository = Deleted files
recycle:keeptree = yes
recycle:versions = yes
recycle:directory_mode = 0770
recycle:exclude = *.tmp ~$* .DS_Store Thumbs.db
hide files = /.DS_Store/._*/desktop.ini/Thumbs.db/
END
    local person
    for person in "${people[@]}"; do
        printf '\n[%s]\ncomment = Only for %s\npath = /srv/files/%s\nvalid users = %s\nread only = no\ncreate mask = 0600\ndirectory mask = 0700\n' \
            "$person" "$person" "$person" "$person"
    done
    printf '\n[bulk]\ncomment = 4 TB disk for moving large data\npath = /srv/bulk\nvalid users = %s\nread only = no\ncreate mask = 0600\ndirectory mask = 0700\n' "$bulk_owner"
    # The disk belongs to one person as a whole, so everyone writes there under that name.
    printf '\n[bulk-shared]\ncomment = The part of the 4 TB disk for everyone\npath = /srv/bulk/Shared\nvalid users = @family\nforce user = %s\nread only = no\ncreate mask = 0600\ndirectory mask = 0700\n' "$bulk_owner"
    printf '\n[shared]\ncomment = For everyone with a password\npath = /srv/files/shared\nvalid users = @family\nforce group = family\nread only = no\ncreate mask = 0660\ndirectory mask = 0770\n'
}
bulk_there() { [ -e "/dev/disk/by-uuid/$bulk" ]; }
# In the container, a person's number is 100000 lower than on the node. "nofail" lets the node start without the disk.
bulk_line() {
    echo "UUID=$bulk /mnt/bulk ntfs3 uid=$((100000 + $(inside id -u "$bulk_owner"))),gid=$((100000 + $(inside id -g "$bulk_owner"))),fmask=0177,dmask=0077,windows_names,noatime,nodev,nosuid,noexec,nofail,x-systemd.device-timeout=30s,x-systemd.before=pve-guests.service 0 0"
}
bulk_line_there() { grep -qxF "$(bulk_line)" /etc/fstab; }
bulk_mounted() { [ "$(findmnt -no UUID /mnt/bulk)" = "$bulk" ] && findmnt -no OPTIONS /mnt/bulk | grep -qE '^rw(,|$)'; }
# Its own permissions say little, because what is on it can bring its own. The settings of Samba keep everybody else out.
bulk_inside() { [ "$(inside findmnt -no FSTYPE /srv/bulk)" = ntfs3 ] && [ "$(inside stat -c '%U' /srv/bulk)" = "$bulk_owner" ]; }
bulk_only_owner() { [ "$(inside testparm -s --section-name=bulk --parameter-name='valid users' 2>/dev/null)" = "$bulk_owner" ]; }
# Without the disk, nothing may be written into the empty folder, because that would fill the node's own disk.
bulk_folder_safe() { [ "$(findmnt -no TARGET -T /mnt/bulk)" != / ] || [ "$(stat -c '%u %a' /mnt/bulk)" = "0 755" ]; }
conf_is_right() { [ "$(inside cat /etc/samba/smb.conf)" = "$(smb_conf)" ]; }
has_password() { inside pdbedit -L | grep "^$1:" >/dev/null; }
volume_there() { inside findmnt -n /srv/files; }
folders_right() {
    local person
    for person in "${people[@]}"; do [ "$(inside stat -c '%U %a' "/srv/files/$person")" = "$person 700" ] || return 1; done
    [ "$(inside stat -c '%G %a' /srv/files/shared "/srv/files/shared/Deleted files" | sort -u)" = "family 2770" ]
}

# One at a time, because systemctl is content when any of several runs.
services_run() { local unit; for unit in smbd wsdd2 avahi-daemon empty-deleted.timer; do inside systemctl is-active "$unit" || return 1; done; }

only_shared() { inside sh -c 'id -nG "$1" | grep -qw family && ! testparm -s 2>/dev/null | grep -qxE "[[:space:]]*valid users = $1"' sh "$shared_login"; }

cleans_up() { [ "$(inside systemctl show -P Result empty-deleted.service)" = success ]; }

works() {
    local person
    result "$(yes_if has "net0: .*,ip=$address/24,.*")" "its address is $address"
    result "$(yes_if has 'unprivileged: 1')" "it has no rights on the node"
    result "$(yes_if has 'onboot: 1')" "it starts with the node"
    result "$(yes_if has 'protection: 1')" "Proxmox refuses to delete it or its files by accident"
    result "$(yes_if has 'mp0: .*mountoptions=[^,]*discard.*')" "space from deleted files goes back to the node"
    result "$(yes_if running)" "it is running"
    running || return 0
    result "$(yes_if volume_there)" "the files have a volume of their own"
    result "$(yes_if installed)" "Samba is installed"
    installed >/dev/null || return 0
    result "$(yes_if conf_is_right)" "Samba's settings are the ones here"
    result "$(yes_if folders_right)" "each folder is only for the people it belongs to"
    if bulk_there; then
        result "$(yes_if bulk_line_there)" "the node connects the 4 TB disk when it starts"
        result "$(yes_if bulk_mounted)" "the 4 TB disk is connected, and can be written to"
        result "$(yes_if bulk_inside)" "it is in the container"
        result "$(yes_if bulk_only_owner)" "only $bulk_owner can open all of it"
        result "$(yes_if inside test -d '/srv/bulk/Shared/Deleted files')" "it has a folder for everyone"
    else
        result no "the 4 TB disk"
    fi
    result "$(yes_if bulk_folder_safe)" "without that disk, nothing is written in its place"
    result "$(yes_if only_shared)" "the login $shared_login exists, for the shared folder only"
    result "$(yes_if services_run)" "the services run"
    result "$(yes_if cleans_up)" "the recycle bins were emptied without an error, if it was their time yet"
    result "$(yes_if open 445)" "it answers on $address"
    result "$(yes_if silent 22)" "it has no SSH"
    for person in "${people[@]}" "$shared_login"; do
        has_password "$person" || echo "to do:   $person has no password yet: pct exec $id -- smbpasswd -a $person"
    done
}

command -v pct >/dev/null || fail "this runs on a Proxmox node"
[ "$(id -u)" -eq 0 ] || fail "this needs root"
elsewhere=$(find /etc/pve/nodes -name "$id.conf" ! -path "/etc/pve/nodes/$(hostname)/*" | cut -d/ -f5)
[ -z "$elsewhere" ] || fail "number $id is on $elsewhere. Run this there"
if exists; then has "hostname: $name" || fail "number $id is something else"; fi

if [ "$apply" = no ]; then
    if exists; then works; else result no "container $id, $name"; fi
    echo "Nothing was changed."
    [ "$problems" -eq 0 ] || exit 3
    exit 0
fi

if ! exists; then
    [ "$(hostname)" = "$node" ] || fail "a new one is made on $node. Run this there"
    ! in_use "$address" || fail "something at home already uses $address"
    free=$(pvesm status --storage local-lvm | awk 'NR == 2 {print int($6 / 1048576)}')
    [ "$free" -gt $((size + 100)) ] || fail "only $free GB are free for guests"
    if [ ! -e "/var/lib/vz/template/cache/$template" ]; then
        pveam update >/dev/null
        pveam download local "$template"
    fi
    pct create "$id" "local:vztmpl/$template" --hostname "$name" --unprivileged 1 --features nesting=1 \
        --cores 2 --memory 1024 --swap 256 --rootfs local-lvm:8 --timezone Australia/Sydney \
        --mp0 "local-lvm:$size,mp=/srv/files,mountoptions=discard;noatime;nodev;nosuid" \
        --net0 "name=eth0,bridge=vmbr0,hwaddr=$card,ip=$address/24,gw=$gateway,ip6=manual" \
        --description "Photos and files for the home. Made by StorageServer/create.sh"
fi
has 'onboot: 1' || pct set "$id" --onboot 1
has 'protection: 1' || pct set "$id" --protection 1
has "nameserver: 9.9.9.9 149.112.112.112" || pct set "$id" --nameserver "9.9.9.9 149.112.112.112" --searchdomain home.arpa
running || pct start "$id"
for _ in $(seq 60); do if inside getent ahostsv4 deb.debian.org >/dev/null 2>&1; then break; fi; sleep 1; done
inside getent ahostsv4 deb.debian.org >/dev/null || fail "the container can't look up names"
volume_there >/dev/null || fail "the volume for the files is not there"

if ! installed >/dev/null; then
    echo "Updating Debian in the container and installing Samba. This takes a few minutes."
    inside env DEBIAN_FRONTEND=noninteractive sh -ec '
        # Nothing logs in to it and it sends no mail: "pct enter 112" on the node is the way in.
        systemctl disable -q --now ssh.service ssh.socket postfix.service 2>/dev/null || true
        apt-get -qq update
        apt-get -qq -y full-upgrade >/dev/null
        # wsdd2 shows it under Network in Windows, avahi-daemon on Apple devices.
        apt-get -qq -y install samba samba-vfs-modules attr smbclient wsdd2 avahi-daemon unattended-upgrades >/dev/null
        printf "%s\n" "APT::Periodic::Update-Package-Lists \"1\";" "APT::Periodic::Unattended-Upgrade \"1\";" >/etc/apt/apt.conf.d/20auto-upgrades'
fi

# People can't log in to the container itself. Only what is missing is made, and what is in a folder is never touched.
# shellcheck disable=SC2016 # The variables are for the shell inside.
inside sh -ec '
    getent group family >/dev/null || groupadd family
    login=$1; shift
    id "$login" >/dev/null 2>&1 || useradd --no-create-home --shell /usr/sbin/nologin "$login"
    usermod -aG family "$login"
    for person; do
        id "$person" >/dev/null 2>&1 || useradd --no-create-home --shell /usr/sbin/nologin "$person"
        usermod -aG family "$person"
        if [ ! -d "/srv/files/$person" ]; then install -d -o "$person" -g "$person" -m 700 "/srv/files/$person" "/srv/files/$person/Photos" "/srv/files/$person/Files"; fi
    done
    if [ ! -d /srv/files/shared ]; then install -d -g family -m 2770 /srv/files/shared /srv/files/shared/Photos /srv/files/shared/Files; fi
    # If somebody else could not write here, what they delete would be gone at once. "install -d" also puts right one that is there.
    install -d -g family -m 2770 "/srv/files/shared/Deleted files"' sh "$shared_login" "${people[@]}"

# The 4 TB disk is only connected, never formatted or repaired. The rest works without it.
if [ ! -d /mnt/bulk ]; then install -d -m 755 /mnt/bulk; fi
if ! bulk_line_there; then
    cp -p /etc/fstab "/etc/fstab.before-bulk-$(date +%s)"
    { grep -vE '^[^#[:space:]]+[[:space:]]+/mnt/bulk[[:space:]]' /etc/fstab; bulk_line; } >/etc/fstab.new
    chmod 644 /etc/fstab.new
    mv /etc/fstab.new /etc/fstab
    systemctl daemon-reload
fi
if bulk_there && ! findmnt /mnt/bulk >/dev/null; then mount /mnt/bulk || echo "The 4 TB disk did not connect."; fi
if ! has 'mp1: /mnt/bulk,mp=/srv/bulk'; then
    # Proxmox refuses this while the protection is on. It comes back on at once, also if this fails.
    trap 'pct set "$id" --protection 1' EXIT
    pct set "$id" --protection 0
    pct set "$id" --mp1 /mnt/bulk,mp=/srv/bulk
    pct set "$id" --protection 1
    trap - EXIT
fi
# Only if the node has the disk connected: otherwise a restart helps nobody, and interrupts those who use the other folders.
if findmnt /mnt/bulk >/dev/null && ! bulk_inside 2>/dev/null; then
    echo "Restarting the container, so that it sees the disk."
    pct reboot "$id"
    for _ in $(seq 30); do if bulk_inside 2>/dev/null; then break; fi; sleep 1; done
fi

if bulk_inside 2>/dev/null; then
    inside runuser -u "$bulk_owner" -- mkdir -p "/srv/bulk/Shared/Deleted files" || echo "The folder for everyone on the 4 TB disk could not be made."
fi

if ! conf_is_right 2>/dev/null; then
    smb_conf | inside sh -ec 'cat >/etc/samba/smb.conf.new; testparm -s /etc/samba/smb.conf.new >/dev/null 2>/tmp/testparm || { cat /tmp/testparm; exit 1; }
        mv /etc/samba/smb.conf.new /etc/samba/smb.conf'
    inside systemctl disable -q --now nmbd.service 2>/dev/null || true
    inside systemctl restart smbd.service
fi

# Emptied by the day a file was deleted: moving it into the bin sets its change time. It looks in the bins and nowhere else.
inside sh -ec 'cat >/usr/local/sbin/empty-deleted && chmod 755 /usr/local/sbin/empty-deleted' <<END
#!/bin/sh
# Deletes for good what was deleted more than so many days ago. Written by StorageServer/create.sh.
set -eu
for bin in /srv/files/*/"Deleted files" /srv/bulk/"Deleted files" /srv/bulk/Shared/"Deleted files"; do
    [ -d "\$bin" ] && [ ! -L "\$bin" ] || continue
    find "\$bin" -mindepth 1 ! -type d -ctime "+\${1:-$keep_deleted}" -delete
    find "\$bin" -mindepth 1 -type d -empty -delete
done
END
inside sh -ec "
    printf '%s\n' '[Unit]' 'Description=Delete what has been in the recycle bins for $keep_deleted days' '[Service]' 'Type=oneshot' \
        'ExecStart=/usr/local/sbin/empty-deleted' >/etc/systemd/system/empty-deleted.service
    printf '%s\n' '[Unit]' 'Description=Empty the recycle bins every night' '[Timer]' 'OnCalendar=04:30' 'Persistent=true' '[Install]' 'WantedBy=timers.target' >/etc/systemd/system/empty-deleted.timer
    systemctl daemon-reload
    systemctl start empty-deleted.service
    systemctl enable -q --now smbd.service wsdd2.service avahi-daemon.service empty-deleted.timer"

for _ in $(seq 20); do if open 445 2>/dev/null; then break; fi; sleep 1; done
works
[ "$problems" -eq 0 ] || fail "not everything is as it should be"
echo "Done."
