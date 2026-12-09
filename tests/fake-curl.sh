#!/bin/bash
set -eu
printf 'call\n' >> "$FAKE_CALLS"
output=''
portal=false
head=false
headers=''
url=''
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) output="$2"; shift ;;
        --data) portal=true; shift ;;
        -sI) head=true ;;
        -D) headers="$2"; shift ;;
        https://*) url="$1" ;;
    esac
    shift
done
if [ "$url" = 'https://eshop.giants-software.com/download.php' ]; then
    [ "${FAKE_FORM_FAIL:-false}" = false ] || exit 22
    printf 'HTTP/1.1 302 Found\r\nLocation: https://cdn16.giants-software.com/test/FarmingSimulator25_test_ESD.img\r\n\r\n' > "$headers"
elif "$portal"; then
    [ "${FAKE_FAIL:-false}" = false ] || exit 22
    if [ "${FAKE_FORM:-false}" = true ]; then
        printf '%s' '<article class="product-card-main"><form class="download-primary-form" method="post" action="/download.php" data-default-downloads="{&quot;windows&quot;:{&quot;id&quot;:42,&quot;caption&quot;:&quot;Windows IMG&quot;}}"><input name="activationKey" value="TEST-KEY"><input name="downloadId" value="42"></form></article>' > "$output"
    else
        printf '<a href="https://cdn.giants-software.com/test/FarmingSimulator25_test_ESD.img">test</a>' > "$output"
    fi
elif "$head"; then
    printf 'Content-Length: 4\r\n'
else
    if [ "${FAKE_TRANSFER_FAIL:-false}" = true ]; then
        printf 'te' > "$output"
        exit 7
    fi
    printf 'test' > "$output"
fi
