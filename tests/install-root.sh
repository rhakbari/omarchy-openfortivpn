#!/bin/bash
# Exercises ofv-install-root's directive allowlist against a scratch directory.
# Needs no real root; see edit-root.sh.
set -uo pipefail
here=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
dir=$(mktemp -d); trap 'rm -rf -- "$dir"' EXIT
mkdir "$dir/conf"
sed "s|^readonly conf_dir=.*|readonly conf_dir=$dir/conf|" "$here/ofv-install-root" >"$dir/helper"
cp "$here/ofv-check-root" "$dir/"
failed=0
# try <accept|reject> <label> <profile, printf format>
try() {
  local got=reject sum
  printf "$3" >"$dir/in"; rm -f "$dir/conf/t.conf"
  sum=$(sha256sum <"$dir/in")
  unshare -r bash "$dir/helper" t "${sum%% *}" <"$dir/in" >/dev/null 2>&1 && cmp -s "$dir/in" "$dir/conf/t.conf" && got=accept
  [[ $got == reject && -n $(ls -A "$dir/conf") ]] && got="reject but left files"
  if [[ $got == "$1" ]]; then echo "ok   $2"; else echo "FAIL $2: $got"; failed=1; fi
}
try accept "password profile" '# mine\n\nhost = h\nport=443\r\nusername = u\npassword = a=b #c\ntrusted-cert = ab\nset-dns = 0\n'
try accept "SAML profile, no final newline" 'host = h\nsaml-login = 8020'
try accept "certificate files" 'host = h\nuser-cert = /etc/a.pem\nuser-key = /etc/a.key\nca-file = /etc/ca.pem\n'
try accept "commented-out directive" 'host = h\n#pppd-plugin = /tmp/x.so\n'
for key in pppd-plugin pppd-call pppd-log pppd-ipparam pinentry ppp-system something-new; do
  try reject "$key" "host = h\n$key = /tmp/x\n"
done
try reject "indented directive" 'host = h\n \t pppd-plugin\v = /tmp/x\n'
try reject "last line without newline" 'host = h\npppd-plugin=/tmp/x'
try reject "key made of two allowed keys" 'host = h\nhost port = x\n'
try reject "NUL byte" 'host = h\n#\\0\npppd\0-plugin = /tmp/x\n'
try reject "PKCS#11 module" 'host = h\nuser-cert = pkcs11:module-path=/tmp/x.so\n'
try reject "no host" 'port = 443\n'
exit $failed
