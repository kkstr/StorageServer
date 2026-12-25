#!/bin/bash
# Runs create.sh from start to end in a folder of its own, with stand-ins for Proxmox, the disk and the container, and then the
# nightly clean-up that it writes. It needs no root and touches nothing outside that folder. It does need Samba's "testparm".
#
#   bash test/create.sh
set -Eeuo pipefail
trap 'echo "failed at line $LINENO: $BASH_COMMAND" >&2; tail -n 15 "$S/out" "$S/log" >&2' ERR
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
testparm=$(command -v testparm) || { echo "testparm is missing: apt-get install samba-common-bin" >&2; exit 1; }
S=$(mktemp -d) # Stands for the root of both the node and the container.
trap 'rm -rf "${S:?}"' EXIT
export S testparm
uuid=BADCF170DCF12773

step() { echo "== $*"; }
fails() { if "$@"; then echo "should have failed: $*" >&2; return 1; fi; }
has() { grep -F -- "$1" "$S/out" >/dev/null || { echo "not said: $1" >&2; return 1; }; }
count() { grep -c -- "$1" "$S/log" || true; } # How often a command was given.

# The same script, with its folders inside $S. Fixed names in fstab and in Proxmox's settings stay as they are.
sed -E "s#(^|[^A-Za-z0-9_/.\$])/(srv|etc|usr/local|dev/disk|mnt|tmp|var/lib/vz)/#\1$S/\2/#g; s#$S/mnt/bulk (ntfs3|\\\$)#/mnt/bulk \1#; s#$S/mnt/bulk,mp=$S/srv#/mnt/bulk,mp=/srv#g; s#(mp1:? )$S/mnt/bulk,mp=/srv#\1/mnt/bulk,mp=/srv#g" \
    "$here/create.sh" >"$S/create.sh"

mkdir -p "$S/bin"
stand_in() { { echo '#!/bin/bash'; cat; } >"$S/bin/$1"; chmod 755 "$S/bin/$1"; }
stand_in quiet <<<'exit 0'
for name in pveam sleep useradd groupadd usermod; do ln -s quiet "$S/bin/$name"; done
stand_in apt-get <<<'case "$*" in *samba*) for name in smbd wsdd2 avahi-daemon; do ln -sf quiet "$S/bin/$name"; done ;; esac'
stand_in ip <<<'exit 1'
stand_in ping <<<'exit 1'
stand_in pdbedit <<<'exit 1'
stand_in hostname <<<'echo pve'
stand_in pvesm <<<'printf "Name\nlocal-lvm lvmthin active 0 0 943718400 0\n"'
stand_in id <<<'case "$*" in -u) echo 0 ;; "-u "* | "-g "*) echo 1000 ;; "-nG "*) echo "$2 family" ;; esac'
stand_in getent <<<'exit 0'
stand_in runuser <<<'[ ! -e "$S/full" ] || { echo "No space left on device" >&2; exit 1; }; shift 3; exec "$@"'
stand_in systemctl <<<'echo "systemctl $*" >>"$S/log"; case "$*" in *Result*) echo success ;; esac'
# Without root nobody can be given a file.
stand_in install <<'END'
args=(); while [ $# -gt 0 ]; do case $1 in -o | -g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
exec /usr/bin/install "${args[@]}"
END
stand_in stat <<'END'
last=${!#}
case "$*" in *'%u %a'*) echo "0 755" ;; *'%G %a'*) echo "family 2770" ;; *"%U %a"*) echo "${last##*/} 700" ;; *%U*) echo krist ;; esac
END
# The real one, reading the container's settings, with folders that exist here.
stand_in testparm <<'END'
file=$S/etc/samba/smb.conf args=()
for a in "$@"; do if [ -f "$a" ]; then file=$a; else args+=("$a"); fi; done
sed "s#^\[global\]\$#&\nstate directory = $S/tmp\ncache directory = $S/tmp\nlock directory = $S/tmp\npid directory = $S/tmp#" "$file" >"$S/tmp/smb.conf"
"$testparm" "${args[@]}" "$S/tmp/smb.conf"
END
# "mounted" says that the node has the disk, and "inside" that the container has seen it.
stand_in mount <<<'echo "mount $*" >>"$S/log"; [ ! -e "$S/dirty" ] || { echo "wrong fs type, bad superblock" >&2; exit 32; }; touch "$S/mounted"'
stand_in findmnt <<'END'
case "$*" in
    *FSTYPE*) if [ -e "$S/inside" ]; then echo ntfs3; else echo ext4; fi ;;
    *TARGET*) if [ -e "$S/mounted" ]; then echo /mnt/bulk; else echo /; fi ;;
    *srv/files*) ;;
    *) [ -e "$S/mounted" ] || exit 1; case "$*" in *UUID*) echo BADCF170DCF12773 ;; *OPTIONS*) echo rw,noatime ;; esac ;;
esac
END
stand_in timeout <<<'case "$*" in *"/22"*) exit 1 ;; esac'
stand_in pct <<'END'
echo "pct $1 ${*:3}" | head -n 1 >>"$S/log"
what=$1; shift 1
case $what in
    config) cat "$S/conf" 2>/dev/null ;;
    status) if [ -e "$S/running" ]; then echo "status: running"; else echo "status: stopped"; fi ;;
    create) printf '%s\n' 'hostname: nas' 'unprivileged: 1' 'net0: name=eth0,ip=192.168.0.15/24,gw=x' 'mp0: x,mp=/srv/files,mountoptions=discard;noatime' >"$S/conf" ;;
    set)
        name=${2#--}
        if [ "$name" = mp1 ] && { grep -qx 'protection: 1' "$S/conf" || [ -e "$S/mp1-fails" ]; }; then echo "refused by Proxmox" >&2; exit 1; fi
        sed -i "/^$name: /d" "$S/conf"; echo "$name: $3" >>"$S/conf" ;;
    start | reboot) touch "$S/running"; rm -f "$S/inside"; if [ -e "$S/mounted" ] && grep -q '^mp1' "$S/conf"; then touch "$S/inside"; fi ;;
    exec) shift 2; exec "$@" ;;
esac
END
export PATH=$S/bin:$PATH

fresh() { # A node with the disk in it, and no container.
    rm -rf "${S:?}"/{conf,running,mounted,inside,dirty,full,mp1-fails,log,out,srv,etc,usr,mnt,tmp,dev}
    mkdir -p "$S"/{srv/files,srv/bulk,etc/samba,etc/pve/nodes/pve,etc/systemd/system,etc/apt/apt.conf.d,usr/local/sbin,mnt,tmp,dev/disk/by-uuid,var/lib/vz/template/cache}
    # The last line has no end, as an editor can leave it.
    printf '# /mnt/bulk is only a word here\n/dev/pve/root / ext4 errors=remount-ro 0 1\nproc /proc proc defaults 0 0' >"$S/etc/fstab"
    cp "$S/etc/fstab" "$S/fstab-before"
    touch "$S/dev/disk/by-uuid/$uuid" "$S/log"
}
apply() { : >"$S/log"; bash "$S/create.sh" --apply >"$S/out" 2>&1; }
fstab_right() { # The old lines as they were, and one new one.
    diff <(cat "$S/fstab-before"; echo) <(grep -v '^UUID=' "$S/etc/fstab") && [ "$(grep -c "^UUID=$uuid /mnt/bulk ntfs3 uid=101000,gid=101000,.*nofail" "$S/etc/fstab")" = 1 ]
}
protected() { [ "$(grep '^protection' "$S/conf")" = 'protection: 1' ]; }

step "Checking changes nothing"
fresh
rc=0; bash "$S/create.sh" >"$S/out" 2>&1 || rc=$?
[ "$rc" = 3 ]; has 'Nothing was changed'; [ ! -e "$S/conf" ]; cmp "$S/etc/fstab" "$S/fstab-before"

step "From nothing"
apply; has 'Done.'; fstab_right; protected
[ "$(count '^pct reboot')" = 1 ]; [ -d "$S/srv/bulk/Shared/Deleted files" ]
[ "$(find "$S/etc" -name 'fstab.*' | wc -l)" = 1 ] # The copy from before.

step "Again: nothing is written, mounted or restarted"
cp "$S/etc/fstab" "$S/fstab-now"; apply; has 'Done.'; cmp "$S/etc/fstab" "$S/fstab-now"; protected
[ "$(count '^pct reboot\|^pct set\|^mount\|restart smbd')" = 0 ]
[ "$(find "$S/etc" -name 'fstab.*' | wc -l)" = 1 ]

step "An older line for the disk is replaced"
sed -i "s#^UUID=.*#UUID=$uuid	/mnt/bulk	ntfs3 ro 0 0#" "$S/etc/fstab"; apply; fstab_right

step "A login with more than the shared folders is noticed"
cp "$S/etc/samba/smb.conf" "$S/smb.conf"
sed -i 's/^valid users = krist$/valid users = shared/' "$S/etc/samba/smb.conf"
rc=0; bash "$S/create.sh" >"$S/out" 2>&1 || rc=$?
[ "$rc" = 3 ]; has 'MISSING: the login shared exists, for the shared folder only'
cp "$S/smb.conf" "$S/etc/samba/smb.conf"

step "The disk doesn't mount: the rest works, and the container isn't restarted for it"
fresh; touch "$S/dirty"
for _ in 1 2; do
    fails apply; has 'The 4 TB disk did not connect'; has 'MISSING: the 4 TB disk is connected'; has "ok:      Samba's settings"
    [ "$(count '^pct reboot')" = 0 ]; protected; fstab_right
done
rm "$S/dirty"; apply; has 'Done.'; [ "$(count '^pct reboot')" = 1 ]

step "The disk is not there"
fresh; rm "$S/dev/disk/by-uuid/$uuid"; fails apply; has 'MISSING: the 4 TB disk'; has "ok:      Samba's settings"
[ "$(count '^pct reboot\|^mount')" = 0 ]; [ ! -e "$S/srv/bulk/Shared" ]

step "The disk is full or read-only: the rest is set all the same"
fresh; touch "$S/full"; fails apply; has "MISSING: it has a folder for everyone"; has "ok:      Samba's settings"

step "Proxmox refuses the disk: the protection is on again"
fresh; touch "$S/mp1-fails"; fails apply; [ "$(count 'protection 0')" = 1 ]; protected

step "The nightly clean-up"
fresh; apply
files=$S/srv/files bulk=$S/srv/bulk clean=$S/usr/local/sbin/empty-deleted
mkdir -p "$files/krist/Deleted files/a b/c" "$files/other" "$bulk/Deleted files/x" "$bulk/mine/Deleted files" "$S/outside"
touch "$files/krist/Deleted files/a b/c/one" "$files/krist/Deleted files/"$'two\nlines' "$files/shared/Deleted files/three" \
    "$bulk/Deleted files/x/four" "$bulk/Shared/Deleted files/five" # In the bins.
touch "$files/krist/keep" "$files/shared/keep" "$bulk/keep" "$bulk/Shared/keep" "$bulk/mine/Deleted files/keep" "$S/outside/keep"
ln -s "$S/outside" "$files/krist/Deleted files/link"; ln -s "$S/outside" "$files/other/Deleted files"
in_bins() { find "$files/krist/Deleted files" "$files/shared/Deleted files" "$bulk/Deleted files" "$bulk/Shared/Deleted files" -mindepth 1 ! -type d -printf x | wc -c; }
sh "$clean"; [ "$(in_bins)" = 6 ] # Everything was deleted just now.
sh "$clean" -1; [ "$(in_bins)" = 0 ] # As if all of it were too old.
[ "$(find "$S/srv" "$S/outside" -name keep | wc -l)" = 6 ]
for bin in "$files/krist" "$files/shared" "$bulk" "$bulk/Shared"; do [ -d "$bin/Deleted files" ]; done
[ ! -e "$files/krist/Deleted files/a b" ]

step "test.sh: a connection that fails is no proof that nothing can be seen"
eval "$(sed -n '/^bulk_stays_inside() /p' "$here/test.sh")"
in_share() { echo "$answer"; [ "$answer" != "Connection refused" ]; }
answer='Connection refused'; fails bulk_stays_inside
answer='  Shared                              D        0  Fri Dec 25 16:53:38 2026'; fails bulk_stays_inside
answer='  Deleted files                       D        0  Fri Dec 25 16:53:38 2026'; bulk_stays_inside >/dev/null

echo; echo "all passed"
