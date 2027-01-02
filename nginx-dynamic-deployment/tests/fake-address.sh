#!/bin/bash
# After rate-limit.sh: can a blocked machine escape with a false X-Forwarded-For?
# Only against my own server.
for i in 1 2 3 4 5; do
  curl -s -o /dev/null -w "%{http_code} " -H "X-Forwarded-For: 8.8.8.$i" \
    -H "Content-Type: application/json" \
    -d '{"email":"nobody@lab.local"}' http://app.lab.local/api/auth/forgot-password
done; echo
