#!/usr/bin/env bash
# Checks when bootstrap hides Chat's password form. Hidden only when Google sign-in is fully set up
# and the admin can sign in with Google too; otherwise nobody (or the admin) would be locked out.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# assert_login_form <expected true|false> <client id> <client secret> <admin e-mail> <case>
assert_login_form() {
  local expected=$1 visible
  visible=$(GOOGLE_CLIENT_ID=$2 GOOGLE_CLIENT_SECRET=$3 WEBUI_ADMIN_EMAIL=$4 login_form_visible)
  [ "$visible" = "$expected" ] || fail "$5: password form visible=$visible, expected $expected"
  pass "$5: password form visible=$visible"
}

assert_login_form true  ""          ""       "spravce@$SCHOOL_EMAIL_DOMAIN" "no Google client yet"
assert_login_form false "client-id" "secret" "spravce@$SCHOOL_EMAIL_DOMAIN" "Google client and a school admin"
assert_login_form true  "client-id" ""       "spravce@$SCHOOL_EMAIL_DOMAIN" "client id without its secret"
assert_login_form true  "client-id" "secret" "spravce@gmail.com"            "admin outside the school domain"
assert_login_form true  "client-id" "secret" ""                             "no admin e-mail"
