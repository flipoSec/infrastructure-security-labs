#!/bin/bash
# 21 requests on "forgot password": 20 are accepted, then 429.
# The email does not exist, so no email leaves.
# Only against my own server.
for i in $(seq 21); do
  curl -s -o /dev/null -w "%{http_code} " -H "Content-Type: application/json" \
    -d '{"email":"nobody@lab.local"}' http://app.lab.local/api/auth/forgot-password
done; echo
