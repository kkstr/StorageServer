#!/bin/bash
# Tries the running container as a person would, over the network. Run it as root on the node that has it:
#
#   bash test.sh
#
# It is safe with files on the drive. It makes one temporary person and one temporary folder in "shared", works only in there, and
# removes both at the end, also when it fails or is stopped. It never prints the made-up password.
# Exit status: 0 everything passed, 1 something failed or it could not run.
set -euo pipefail
id=112
[ "$(pct status "$id")" = "status: running" ] || { echo "container $id is not running" >&2; exit 1; }
pct exec "$id" -- env LC_ALL=C.UTF-8 bash -s <<'INSIDE'
set -uo pipefail
address=192.168.0.15
person=probe$RANDOM
folder=test-$person
shared=/srv/files/shared
bin="$shared/Deleted files"
bulk=/srv/bulk/Shared # On the 4 TB disk, if that is there.
work=$(mktemp -d)
clean_up() {
    # Only what carries this run's own name.
    rm -rf "${shared:?}/$folder" "${bin:?}/$folder" "${bulk:?}/$folder" "$bulk/Deleted files/$folder" "$work"
    smbpasswd -x "$person" >/dev/null 2>&1
    userdel "$person" 2>/dev/null
}
trap clean_up EXIT
trap 'exit 1' INT TERM HUP
failed=0
ok() { if "${@:2}" >/dev/null 2>&1; then echo "PASS $1"; else echo "FAIL $1"; failed=1; fi; }

useradd --no-create-home --shell /usr/sbin/nologin -G family "$person" || exit 1
password=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s\n%s\n' "$password" "$password" | smbpasswd -s -a "$person" >/dev/null || exit 1
(umask 077; printf 'username=%s\npassword=%s\n' "$person" "$password" >"$work/login")
cd "$work" || exit 1
in_share() { smbclient -A "$work/login" -m SMB3 "//$address/$1" -c "$2" 2>&1; }
there() { in_share shared "cd $folder; $1"; }
says() { local want=$1 said; shift; said=$("$@" 2>&1); grep -E "$want" <<<"$said"; } # Whether or not the command itself failed.

echo one >one; echo two >two
head -c 50000000 /dev/urandom >large
name='Ünï côdé & (1).txt'
makes_folder() { in_share shared "mkdir $folder" && [ -d "$shared/$folder" ]; }
odd_name() { there "put one \"$name\"" && [ "$(stat -c '%G %a' "$shared/$folder/$name")" = "family 660" ]; }
large_file() { there "put large; get large back" && cmp large back; }
both_kept() { there "put one gone; del gone; put two gone; del gone" && [ "$(find "$bin/$folder" -type f | wc -l)" = 2 ]; }
fresh_stays() { /usr/local/sbin/empty-deleted && [ "$(find "$bin/$folder" -type f | wc -l)" = 2 ]; }
bulk_works() {
    in_share bulk-shared "mkdir $folder; cd $folder; put large; get large bulk-back; put one gone; del gone" && cmp large bulk-back &&
        [ -f "$bulk/Deleted files/$folder/gone" ]
}
bulk_stays_inside() { local seen; seen=$(in_share bulk-shared 'cd ..; ls') && grep -E ' Deleted files +D' <<<"$seen" && ! grep -E ' Shared +D' <<<"$seen"; }
private_closed() { # Every private folder that there is.
    local share
    for share in $(testparm -s 2>/dev/null | sed -n 's/^\[\(.*\)\]$/\1/p' | grep -vxE 'global|shared|bulk-shared'); do
        says ACCESS_DENIED in_share "$share" ls || return 1
    done
}
old_refused() { ! smbclient -A "$work/login" --option='client min protocol=SMB2_02' -m SMB2_10 "//$address/shared" -c ls; }
hidden() { ! says shared smbclient -N -L "//$address"; }

ok "a folder can be made in shared" makes_folder
ok "odd names work, and everyone in the family may change the file" odd_name
ok "a 50 MB file comes back the same" large_file
ok "both deleted files with one name are kept" both_kept
ok "the nightly clean-up leaves what was just deleted" fresh_stays
if [ -d "$bulk" ]; then
    ok "the shared folder on the 4 TB disk works, with its recycle bin" bulk_works
    ok "nothing above that folder can be seen" bulk_stays_inside
fi
ok "other people's private folders are closed" private_closed
ok "nobody gets in without a password" says 'ACCESS_DENIED|LOGON_FAILURE' smbclient -N "//$address/shared" -c ls
ok "nor with a wrong one" says LOGON_FAILURE smbclient -U "$person%wrong" "//$address/shared" -c ls
ok "nor with an SMB version before 3" old_refused
ok "strangers don't see the names of the folders" hidden
exit "$failed"
INSIDE
