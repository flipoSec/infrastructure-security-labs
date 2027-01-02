# Nginx from zero: static sites

I installed Nginx on a clean Ubuntu Server, wrote a complete `nginx.conf` myself, then published a site with its own name. I also watched, with `strace`, how Nginx finds a page on the disk.

![The lab network](screenshots/00-network.png)

## Contents

- [Lab network](#lab-network)
- [Files](#files)
- [How to rebuild it](#how-to-rebuild-it)
- [Master and workers](#master-and-workers)
- [How Nginx finds a page](#how-nginx-finds-a-page)
- [The smallest nginx.conf](#the-smallest-nginxconf)
- [One file for each site](#one-file-for-each-site)
- [Which site answers?](#which-site-answers)
- [root, index and try_files](#root-index-and-try_files)
- [What is $uri?](#what-is-uri)
- [Problems I solved](#problems-i-solved)

## Lab network

| Machine | Role | Address |
|---|---|---|
| `nginx-srvr`: Ubuntu Server 24.04, Nginx 1.24 | Web server | `192.168.1.169` (`ens33`) |
| Client: Ubuntu Desktop | Visitor | `192.168.1.188` |

The server is a VMware virtual machine with one network card, in bridge mode. So it is on my home network, like a physical machine, and the client reaches it directly. The router gives the address with DHCP: change `192.168.1.169` if yours is different.

## Files

| File | Where it goes | What it does |
|---|---|---|
| [static](configs/static) | `/etc/nginx/sites-available/` | The site `static.lab.local` |
| [mini.conf](configs/mini.conf) | `/etc/nginx/` | A complete `nginx.conf` of 19 lines, to learn |
| [site/static/](site/static) | `/var/www/static/` | The pages of `static.lab.local` |
| [site/mini/](site/mini) | `/var/www/mini/` | The page for `mini.conf` |
| [test.sh](test.sh) | On the client | Shows the HTTP code of each address |

## How to rebuild it

On the server, from this folder:

```bash
sudo apt update
sudo apt install -y nginx

sudo cp -r site/static site/mini /var/www/
sudo mkdir -p /var/www/static/empty
echo "<h1>Hello from nginx-server</h1>" | sudo tee /var/www/html/index.html

sudo cp configs/static /etc/nginx/sites-available/
sudo ln -s /etc/nginx/sites-available/static /etc/nginx/sites-enabled/static

# Check before the reload
sudo nginx -t && sudo systemctl reload nginx
```

On the client, give a name to the address of the server, then test:

```bash
echo "192.168.1.169 static.lab.local" | sudo tee -a /etc/hosts
./test.sh
```

## Master and workers

![One master and two workers](screenshots/02-master-and-workers.png)

The master runs as root. It reads the configuration, opens port 80 and starts the workers. The workers run as `www-data` and talk to the visitors.

I killed one worker. The master started a new one at once (3359 is gone, 3525 is new):

![A worker is replaced](screenshots/05-worker-replaced.png)

## How Nginx finds a page

After the installation, Nginx shows its [welcome page](screenshots/01-welcome-page.png). But where does it find it? A program must ask Linux each time it wants to read a file. `strace` shows these questions (`pgrep` gives the numbers of the workers):

```bash
ps -C nginx -o user,pid,ppid,cmd
sudo strace -p "$(pgrep -d, -u www-data nginx)" \
  -e trace=accept4,recvfrom,newfstatat,openat,writev,sendfile,write
```

![strace during one visit of the client](screenshots/03-strace.png)

| What we see | What it means |
|---|---|
| `recvfrom ... "HEAD / HTTP/1.1"` | The client asks for `/` (`HEAD`, because I used `curl -I`) |
| `newfstatat "/var/www/html/"`, two times | `try_files` tests `$uri`, then `$uri/`: it is a folder |
| `index.html` and `index.htm`: `ENOENT` | `index` tries the names in order. These two do not exist |
| `index.nginx-debian.html`: `0` | The third name exists |
| `openat ... index.nginx-debian.html` | Nginx opens this file |

So `try_files` asks "does it exist?", and `index` asks "which page inside this folder?".

When I add my own `index.html`, it wins at once, because it is the first name of the list. No reload is necessary for a page, only for the configuration.

![My own page](screenshots/04-own-page.png)

## The smallest nginx.conf

To understand the big file of Ubuntu, I wrote a small one: [mini.conf](configs/mini.conf).

```bash
sudo cp /etc/nginx/nginx.conf /etc/nginx/nginx.conf.original
sudo cp configs/mini.conf /etc/nginx/mini.conf
sudo cp /etc/nginx/mini.conf /etc/nginx/nginx.conf
sudo nginx -t && sudo systemctl reload nginx
```

![My small site](screenshots/06-mini-site.png)

The line `include /etc/nginx/mime.types;` gives the good label to each file. With it, the style is sent as `text/css`:

![Content-Type: text/css](screenshots/07-css-type.png)

Then put the original file back:

```bash
sudo cp /etc/nginx/nginx.conf.original /etc/nginx/nginx.conf
sudo nginx -t && sudo systemctl reload nginx
```

## One file for each site

The file [static](configs/static) is in `sites-available`, but Nginx reads only `sites-enabled`. Before the link, another site answers:

![Before the link](screenshots/08-before-link.png)

![The link](screenshots/09-enable-site.png)

After the link and the reload:

![After the link](screenshots/10-after-link.png)

## Which site answers?

Same address, same port, two sites. Only the name in the request makes the difference:

![Test of the names](screenshots/11-which-site-answers.png)

| The name in the request | Who answers |
|---|---|
| `static.lab.local` | My site: a `server_name` has exactly this name |
| An invented name | The site with `default_server` |
| The IP address | The site with `default_server` |

## root, index and try_files

![The code of each address](screenshots/12-http-codes.png)

| Address | Code | Why |
|---|---|---|
| `/` | 200 | A folder, and `index` finds `index.html` |
| `/about.html` | 200 | `$uri` is a file |
| `/about` | 404 | Nginx does not add `.html` alone |
| `/docs` | 301 | A folder without the last `/`: Nginx sends the visitor to `/docs/` |
| `/docs/` | 200 | `index` finds `docs/index.html` |
| `/empty/` | 403 | The folder exists, but there is no page inside, and the list of files is not allowed |
| `/nothing` | 404 | Nothing exists, so `=404` |

The 403 is explained in `error.log`, with the address of the visitor:

![The 403 in error.log](screenshots/13-error-log-403.png)

The 404 is only in `access.log`: with `=404`, it is a normal answer, not an error.

## What is $uri?

I asked Nginx to show its own variables, with a temporary block ([my file](screenshots/14-show-uri-config.png)):

```nginx
location /show/ {
    default_type text/plain;
    return 200 "uri = $uri \n file = $document_root$uri \n";
}
```

![The values of the variables](screenshots/15-show-uri-result.png)

`$document_root` is the value of `root`. `$uri` is what the visitor typed after the name of the site. Nginx looks for the two together.

## Problems I solved

| Problem | Cause | Fix |
|---|---|---|
| The server had a second network card that nobody needed | I copied the host-only network of my DNS lab without asking why | Remove the card: the client is on the home network, so one bridged card is enough |
| `static.lab.local` showed the page of another site | The file was only in `sites-available` | Create the link in `sites-enabled`, then reload |
| `style.css` gave 404 after I put the original `nginx.conf` back | The default site uses `/var/www/html`, and my style is in `/var/www/mini` | Normal: my small site exists only with `mini.conf` |
