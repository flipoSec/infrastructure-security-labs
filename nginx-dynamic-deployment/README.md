# Deploying a Spring Boot and React app behind Nginx

I deployed my [authentication app](https://github.com/flipoSec/Authentication) on an Ubuntu Server: Nginx in front, the API as a locked systemd service, PostgreSQL, Redis and real emails with Brevo. Then I attacked it from Kali and looked for the traces in the logs.

This is the second part of the [static Nginx lab](../nginx-static-lab).

![Architecture](screenshots/00-architecture.png)

## Contents

- [Lab network](#lab-network)
- [Files](#files)
- [How to rebuild it](#how-to-rebuild-it)
- [The service and its secrets](#the-service-and-its-secrets)
- [Nginx, one problem at a time](#nginx-one-problem-at-a-time)
- [The app with real emails](#the-app-with-real-emails)
- [Attack tests](#attack-tests)
- [Problems I solved](#problems-i-solved)

## Lab network

| Machine | Role | Address |
|---|---|---|
| `nginx-srvr`: Ubuntu Server 24.04, Nginx 1.24, Java 21 | Server | `192.168.1.169` (`ens33`, bridge) |
| Client: Ubuntu Desktop | Builds the app, visits the site | `192.168.1.188` |
| Kali Linux | Attack tests | On the same network (bridge) |

Only two doors are open from outside: 22 (SSH) and 80 (Nginx). The API, PostgreSQL and Redis listen on `127.0.0.1`.

Screenshots 27, 30 and 33 show `192.168.50.x`: I took them before I moved Kali to the home network.

## Files

| File | Where it goes | What it does |
|---|---|---|
| [app](configs/app) | `/etc/nginx/sites-available/` | The site `app.lab.local` |
| [authapi.service](configs/authapi.service) | `/etc/systemd/system/` | Runs the API, starts it again after a crash, locks it |
| [authapi.env.example](configs/authapi.env.example) | `/etc/authapi/authapi.env` | The variables of the API, with false values |
| [rate-limit.sh](tests/rate-limit.sh) | On a client | 21 requests on "forgot password" |
| [fake-address.sh](tests/fake-address.sh) | On a client | The same, with a false address |
| [attack-tests.sh](tests/attack-tests.sh) | On Kali | Looks for hidden files, then tries 25 wrong passwords |

## How to rebuild it

### 1. Build on the client

```bash
git clone https://github.com/flipoSec/Authentication ~/Authentication
cd ~/Authentication/auth-api
./mvnw clean package -DskipTests

cd ../auth-ui
npm ci
VITE_API_BASE_URL=/ npm run build
grep -c "localhost:8080" dist/assets/*.js    # must be 0
```

Without `VITE_API_BASE_URL=/`, the pages call `localhost:8080`, which is the computer of the visitor.

![The build, with 0 at the end](screenshots/02-frontend-build.png)

### 2. Copy, and compare the fingerprint

```bash
cd ~/Authentication
scp auth-api/target/auth-api-0.0.1-SNAPSHOT.jar ngnx@192.168.1.169:auth-api.jar
scp -r auth-ui/dist ngnx@192.168.1.169:
sha256sum auth-api/target/auth-api-0.0.1-SNAPSHOT.jar
```

| On the client | On the server |
|---|---|
| ![Fingerprint on the client](screenshots/03-copy-and-fingerprint.png) | ![Fingerprint on the server](screenshots/04-same-fingerprint-on-server.png) |

### 3. Prepare the server

Nginx is already installed (see the [static lab](../nginx-static-lab)). Copy the folder `configs/` of this lab to the server, then, from the folder that contains it:

```bash
sudo apt install -y openjdk-21-jre-headless postgresql redis-server

# The database
sudo -u postgres createuser --pwprompt auth_user
sudo -u postgres createdb --owner=auth_user auth_db

# A user that cannot log in, and the JAR
sudo useradd --system --no-create-home --shell /usr/sbin/nologin authapi
sudo mkdir /opt/authapi /etc/authapi
sudo install -o root -g root -m 644 ~/auth-api.jar /opt/authapi/auth-api.jar

# The secrets: only root can read this file
sudo install -m 600 configs/authapi.env.example /etc/authapi/authapi.env
sudo nano /etc/authapi/authapi.env            # write the real values

# The service
sudo cp configs/authapi.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now authapi

# The pages and the site
sudo mkdir /var/www/app
sudo cp -r ~/dist/. /var/www/app/
sudo cp configs/app /etc/nginx/sites-available/
sudo ln -s /etc/nginx/sites-available/app /etc/nginx/sites-enabled/app
sudo nginx -t && sudo systemctl reload nginx
```

On the client:

```bash
echo "192.168.1.169 app.lab.local" | sudo tee -a /etc/hosts
```

Then open `http://app.lab.local`. With the IP address, another site answers: Nginx chooses with the name, and the IP goes to the `default_server`.

## The service and its secrets

The API answers on the server (403, because I have no token), and it created its tables alone:

![The API is alive](screenshots/07-api-alive.png)

From another machine, the port 8080 is closed. The only way is Nginx:

![Port 8080 is refused](screenshots/08-port-8080-refused.png)

![The open doors](screenshots/05-open-ports.png)

The service runs as `authapi`, not root, and systemd takes away what it does not need. `systemd-analyze security` gives 3.1 (a lower score is better):

![The score of the service](screenshots/06-service-locks-score.png)

There is no secret in the JAR, only names of variables:

![No secret in the JAR](screenshots/01-no-secret-in-jar.png)

Where is a secret safe? I made a small false service to compare:

![Two false secrets](screenshots/20-false-secrets.png)

| The secret is in | Who can read it |
|---|---|
| `Environment=` in the service file | Every user of the server |
| The command line | Every user of the server, with `ps` |
| `EnvironmentFile=`, with the rights 600 | Only root, and the app in its memory |

![The real file is refused](screenshots/21-env-file-refused.png)

## Nginx, one problem at a time

I started with a file that only sends the pages, and I added one thing for each error:

| What I saw | Why | What I added |
|---|---|---|
| `/login` works, but F5 gives 404 | There is no file `login`. This address exists only in React | `/index.html` at the end of `try_files` |
| The login gives 405 | Nginx treats `/api/` as a file, and a file refuses `POST` | `location /api/` with `proxy_pass` |
| 401 with `curl`, but 403 "Invalid CORS request" in the browser | Spring receives the host `127.0.0.1:8080`, and the browser says `app.lab.local` | `proxy_set_header Host $host` |
| An old JS file gives the HTML page with the code 200 | The plan B also answers for the missing files | `location /assets/` with `=404` |

| Before F5 | After F5 |
|---|---|
| ![Before F5](screenshots/09-before-f5.png) | ![After F5](screenshots/10-f5-gives-404.png) |

![The login gives 405](screenshots/11-login-gives-405.png)

![401 with curl](screenshots/12-api-answers-401.png)

![CORS refused](screenshots/13-cors-refused.png)

The [final file](configs/app):

![The final Nginx file](screenshots/14-final-nginx-config.png)

## The app with real emails

I create an account, Brevo sends the email, I confirm, and I log in:

![The email](screenshots/15-verification-email.png)

![Confirmed](screenshots/16-email-verified.png)

![My profile](screenshots/17-profile.png)

## Attack tests

These tests are only against my own server.

### My password on the network

The site is in HTTP, so Wireshark shows my password and my token in clear text. BCrypt and JWT do not help here: only HTTPS does.

![The password in clear text](screenshots/18-password-in-clear.png)

![The token in clear text](screenshots/19-token-in-clear.png)

### One visitor blocks everybody

The API allows 20 requests per hour for each address on "forgot password". I sent 21 requests from the client:

![The client is blocked](screenshots/22-laptop-blocked.png)

Then Kali sent its first request, and it was blocked too:

![Kali is blocked too](screenshots/23-kali-blocked-too.png)

Redis shows why. For the API, every visitor is Nginx:

![One counter](screenshots/24-one-counter.png)

The fix has two parts: Nginx sends the real address (`X-Forwarded-For $remote_addr`), and Spring believes it (`SERVER_FORWARDHEADERSSTRATEGY=native`). Now Kali is blocked alone, and the client still receives 200:

![Kali is blocked](screenshots/25-kali-blocked-after-fix.png)

![The client is not blocked](screenshots/26-laptop-not-blocked.png)

![The real address in Redis](screenshots/27-real-address-in-redis.png)

Can Kali escape with a false `X-Forwarded-For`? No, because Nginx replaces it with `$remote_addr`:

![The false address is refused](screenshots/28-fake-address-refused.png)

Many tutorials use `$proxy_add_x_forwarded_for`. It keeps the false address, and here it lets the attacker escape.

### A small attack, and its traces

![The attack from Kali](screenshots/29-attack-from-kali.png)

`/.env` gives 200, but it is not a leak: the size is always 457 bytes, the size of `index.html`. React answers for every unknown address.

Then I looked only at the log:

```bash
sudo awk '{print $1}' access.log | sort | uniq -c | sort -rn
sudo awk '{print $9}' access.log | sort | uniq -c | sort -rn
sudo awk '$7=="/api/auth/login" && $9==401 {print $1}' access.log | sort | uniq -c
sudo awk '$7=="/api/auth/login" {print $4, $1, $9}' access.log | tail -3
```

![The attack in the log](screenshots/30-attack-in-the-log.png)

25 times 401, then 200, from the same address: the attacker found the password. Nothing stopped him, because the limit of the API protects "forgot password" but not the login.

### A crash

I killed Java during a loop of requests. Nginx gives 502, and it writes the reason in `error.log`:

![502 after the crash](screenshots/31-crash-502.png)

![The reason in error.log](screenshots/32-error-log-502.png)

systemd starts the API again after 5 seconds. During this time, the pages still open, because Nginx sends them alone.

### What Kali sees

![nmap](screenshots/33-nmap.png)

Five programs listen on this server, and Kali sees two of them.

## Problems I solved

| Problem | Cause | Fix |
|---|---|---|
| F5 gives 404 | The address exists only in React | `try_files $uri $uri/ /index.html` |
| "Invalid CORS request" in the browser | Nginx did not send the real host | `proxy_set_header Host $host` |
| Everybody gets 429 | One counter for `127.0.0.1` | `SERVER_FORWARDHEADERSSTRATEGY=native` |
| My new account was not in the table `users` | I typed the command on my laptop, which also has a database `auth_db` | Look at the prompt first, then type it on the server |
| The IP address opens another site | Nginx chooses with the name, and the IP goes to `default_server` | Use `app.lab.local` |
