#!/bin/bash
# Shows the HTTP code of each address of the site
for u in / /about.html /about /docs /docs/ /empty/ /nothing; do
  echo "$(curl -s -o /dev/null -w "%{http_code}" http://static.lab.local$u)  $u"
done
