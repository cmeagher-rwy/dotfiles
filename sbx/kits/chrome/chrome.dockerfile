# syntax=docker/dockerfile:1
# An overlay holding only the install script; the install hook runs it at creation, as Chrome's packages need apt.
FROM scratch
COPY --chmod=0755 install-chrome.sh /usr/local/lib/chrome/
