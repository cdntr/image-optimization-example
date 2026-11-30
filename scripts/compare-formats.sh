#!/usr/bin/env sh
# Ask the CDN for the same image as three kinds of client, and print what each one received.
#
#   ./scripts/compare-formats.sh https://www.example.com/images/photo.jpg [more image URLs...]
#
# Environment (all optional):
#   WIDTHS="320 640"   also request each image resized with ?w=<width>
#   ORIGIN_URL=...     the same image straight from your origin, so sizes are shown as a share of
#                      the original (one image URL only). Without it, the plain client is the baseline.
#   BUST=1             add a unique query parameter so every variant starts as a cache MISS
#                      (creates new cache entries: use it on your own site only)
#
# Each variant is requested twice. All requests go to the edge server that answered the first one,
# so the second request shows whether that server cached the variant (X-Proxy-Cache-MT: MISS -> HIT).
# Needs curl 7.57 or later.
set -eu

[ "$#" -ge 1 ] || { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
if [ -n "${ORIGIN_URL:-}" ] && [ "$#" -gt 1 ]; then
  echo "ORIGIN_URL works with one image URL at a time" >&2; exit 2
fi

# Accept headers: Chrome's (AVIF and WebP), a browser with WebP but no AVIF, and curl's default.
ACCEPT_AVIF='image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8'
ACCEPT_WEBP='image/webp,image/*,*/*;q=0.8'
ACCEPT_PLAIN='*/*'

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
token=$(date +%s)

# header NAME FILE: the value of the last NAME header in FILE (redirects leave several blocks).
header() {
  grep -i "^$1:" "$2" 2>/dev/null | tail -n 1 | cut -d: -f2- | tr -d '\r' | sed 's/^ *//'
}

# with_query URL KEY=VALUE: append a query parameter.
with_query() {
  case "$1" in *\?*) printf '%s&%s' "$1" "$2" ;; *) printf '%s?%s' "$1" "$2" ;; esac
}

for url in "$@"; do
  host=$(printf '%s' "$url" | sed -E 's#^[a-zA-Z]+://([^/:]+).*#\1#')
  port=443
  case "$url" in http://*) port=80 ;; esac

  # Find the edge server, then pin every request for this image to it.
  ip=$(curl -sS -o /dev/null -w '%{remote_ip}' -H "Accept: $ACCEPT_PLAIN" "$url")
  case "$ip" in *:*) pin="$host:$port:[$ip]" ;; *) pin="$host:$port:$ip" ;; esac

  baseline=""
  if [ -n "${ORIGIN_URL:-}" ]; then
    baseline=$(curl -sS -o /dev/null -w '%{size_download}' "$ORIGIN_URL")
  fi

  printf '\n%s\nedge server: %s\n\n' "$url" "$ip"
  printf '%-8s %-14s %-6s %-12s %10s %8s  %-11s %s\n' size client status type bytes "vs base" cache vary

  for size in full ${WIDTHS:-}; do
    target=$url
    [ "$size" = full ] || target=$(with_query "$target" "w=$size")
    [ "${BUST:-}" = 1 ] && target=$(with_query "$target" "cdntr_cmp=$token")

    rows=""
    for client in plain webp-browser avif-browser; do
      case $client in
        avif-browser) accept=$ACCEPT_AVIF ;;
        webp-browser) accept=$ACCEPT_WEBP ;;
        *)            accept=$ACCEPT_PLAIN ;;
      esac
      first="$tmp/1.h"; second="$tmp/2.h"
      curl -sS -o /dev/null -D "$first" --resolve "$pin" -H "Accept: $accept" "$target"
      result=$(curl -sS -o /dev/null -D "$second" --resolve "$pin" -H "Accept: $accept" \
        -w '%{http_code} %{size_download}' "$target")
      status=${result% *}
      bytes=${result#* }
      type=$(header content-type "$second" | cut -d';' -f1)
      cache="$(header x-proxy-cache-mt "$first")->$(header x-proxy-cache-mt "$second")"
      vary=$(header vary "$second")

      # Without ORIGIN_URL, the plain client's answer (requested first) is the baseline for its size.
      if [ -z "${ORIGIN_URL:-}" ] && [ "$client" = plain ]; then baseline=$bytes; fi
      # A resized image is never compared with the full-size original.
      share="-"
      if [ -n "$baseline" ] && [ "$baseline" -gt 0 ] && { [ "$size" = full ] || [ -z "${ORIGIN_URL:-}" ]; }; then
        share=$(awk -v a="$bytes" -v b="$baseline" 'BEGIN { printf "%.1f%%", 100 * a / b }')
      fi
      rows="$rows$(printf '%-8s %-14s %-6s %-12s %10s %8s  %-11s %s' \
        "$size" "$client" "$status" "${type:--}" "$bytes" "$share" "$cache" "${vary:--}")
"
    done
    printf '%s' "$rows"
  done
  if [ -n "${ORIGIN_URL:-}" ]; then
    printf '\nvs base = share of the original'"'"'s bytes (full size only: a resized image is a different picture).\n'
  else
    printf '\nvs base = share of what the plain client received at the same size.\n'
  fi
done
