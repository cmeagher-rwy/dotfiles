# syntax=docker/dockerfile:1
# An overlay holding only the scripts: the install hook runs install-chrome.sh at creation, as Chrome's packages need
# apt, and the startup hook runs trust-system-cas.sh.
FROM scratch
COPY --chmod=0755 install-chrome.sh trust-system-cas.sh /usr/local/lib/chrome/
