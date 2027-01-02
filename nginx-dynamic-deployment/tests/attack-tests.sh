#!/bin/bash
# Only against my own server nginx-srvr.
SITE=http://app.lab.local

# 1. look for files that should not be there
for page in /.env /.git/config /backup.zip /wp-login.php /phpmyadmin/ /server-status \
            /api/admin/users /api/actuator /assets/app.js.map; do
  curl -s -o /dev/null -w "%{http_code} %{size_download} $page\n" $SITE$page
done

# 2. 25 wrong passwords, then the right one
login() {
  curl -s -o /dev/null -w "%{http_code} " -H "Content-Type: application/json" \
    -d "{\"email\":\"$EMAIL\",\"password\":\"$1\"}" $SITE/api/auth/login
}
read -p "My test account (email): " EMAIL
read -s -p "Its password: " GOOD; echo
for n in $(seq 25); do login "wrong-password-$n"; done
login "$GOOD"; echo
