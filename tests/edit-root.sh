#!/bin/bash
# Exercises ofv-edit-root against a scratch directory. Needs no real root:
# unshare maps the current user to uid 0 so the helper's chown succeeds.
set -uo pipefail
here=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
dir=$(mktemp -d); trap 'rm -rf -- "$dir"' EXIT
sed "s|^readonly conf_dir=.*|readonly conf_dir=$dir|" "$here/ofv-edit-root" >"$dir/helper"
cp "$here/ofv-check-root" "$dir/"
a=$(printf 'a%.0s' {1..64}) b=$(printf 'b%.0s' {1..64})
failed=0
edit() { unshare -r bash "$dir/helper" "$@"; }
reset() { printf '# mine\nhost = old.example\nport=443\nusername = u\npassword = p=w #1\nset-dns = 0\ntrusted-cert = %s\ntrusted-cert = %s\nhost = last.example' "$a" "$b" >"$dir/t.conf"; }
check() { if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1"; diff <(echo "$3") <(echo "$2"); failed=1; fi; }

reset; orig=$(<"$dir/t.conf")
out=$(edit t </dev/null)
check "reads settings, last host wins" "$out" "$(printf 'host=last.example\nport=443\nusername=u\nrealm=\ntrusted-cert=%s %s\nsaml-login=\nhas-password=yes\nready' "$a" "$b")"
check "cancel writes nothing" "$(<"$dir/t.conf")" "$orig"
edit t <<<"host=new.example" >/dev/null
check "no commit writes nothing" "$(<"$dir/t.conf")" "$orig"

printf 'host=last.example\nport=443\nusername=u2\npassword=\nrealm=r\ntrusted-cert=%s\nsaml-login=8020\ncommit\n' "$a" | edit t >/dev/null
check "saves, keeps password, comments and other keys" "$(<"$dir/t.conf")" "$(printf '# mine\nhost = last.example\nport = 443\nusername = u2\npassword = p=w #1\nset-dns = 0\ntrusted-cert = %s\nrealm = r\nsaml-login = 8020' "$a")"
check "mode is 0600" "$(stat -c %a "$dir/t.conf")" 600

printf 'host=h\npassword=n3w \\t$(id)\ncommit\n' | edit t >/dev/null
check "new password stored literally" "$(grep ^password "$dir/t.conf")" 'password = n3w \t$(id)'

for moved in 'host=new.example\nport=443' 'host=last.example\nport=10443'; do
  reset
  printf "$moved\ncommit\n" | edit t >/dev/null 2>&1; status=$?
  check "needs the password again: $moved" "$status $(<"$dir/t.conf")" "2 $orig"
  reset
  printf "$moved\npassword=again\ncommit\n" | edit t >/dev/null
  check "accepts a retyped password: $moved" "$(grep ^password "$dir/t.conf")" 'password = again'
  reset
  printf "$moved\nsaml-login=8020\ncommit\n" | edit t >/dev/null
  check "SAML move drops the password: $moved" "$(grep -c ^password "$dir/t.conf")" 0
done

for bad in 'pppd-plugin=/tmp/x.so' 'pinentry=/tmp/x' 'host=a b' 'host=' 'port=70000' 'port=0' 'saml-login=x' 'trusted-cert=abc' $'realm=a\tb' "username=$a$a"; do
  reset
  printf 'host=h\n%s\ncommit\n' "$bad" | edit t >/dev/null 2>&1; status=$?
  check "rejects ${bad:0:30}" "$((status != 0)) $(<"$dir/t.conf")" "1 $orig"
done
printf 'host=h\npppd-plugin=/tmp/x.so\n' >"$dir/t.conf"; old=$(<"$dir/t.conf")
printf 'host=h\ncommit\n' | edit t >/dev/null 2>&1
check "refuses to save an older unsafe profile" "$? $(<"$dir/t.conf")" "3 $old"
bash "$dir/ofv-check-root" "$dir/t.conf" 2>/dev/null
check "start check refuses it" $? 3
reset
bash "$dir/ofv-check-root" "$dir/t.conf"
check "start check passes a clean one" $? 0
ln -s t.conf "$dir/l.conf"
for n in ../t l missing ''; do edit "$n" </dev/null >/dev/null 2>&1; check "rejects name '$n'" $? 2; done

{ sleep 1; echo "# touched" >>"$dir/t.conf"; printf 'host=last.example\ncommit\n'; } | edit t >/dev/null 2>&1
check "refuses a profile changed meanwhile" "${PIPESTATUS[1]}" 4
check "leaves no temp files" "$(ls -A "$dir" | sort | tr '\n' ' ')" "helper l.conf ofv-check-root t.conf "
exit $failed
