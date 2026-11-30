# Edge image optimization on CDNTR: AVIF, WebP and resizing without changing your URLs

A small, runnable example for [CDNTR](https://cdn.com.tr/en) (CDN.com.tr) image optimization: the edge converts
JPEG and PNG to AVIF or WebP for each browser, resizes on request with `?w=` and `?h=`, and caches every variant.
The script in this repository asks the CDN for the same image as three kinds of client and shows, byte by byte,
what each one received.

It accompanies [AVIF vs WebP: what we measured on real images](https://cdntrhq.substack.com/p/avif-vs-webp-what-we-measured-on)
and the [image optimization documentation](https://cdn.com.tr/en/help/cache-security-purge/image-optimization).

## How it works

```
browser --(Accept: image/avif,image/webp,...)--> CDNTR edge --> your origin (the original photo.jpg)
                                                     |
                                    converts, resizes, caches one copy per format and size
```

- **Same URL for everyone.** Your HTML keeps `photo.jpg`. The edge reads the browser's `Accept` header and answers
  that one URL with AVIF, WebP or the original format, with `Vary: Accept` so that shared caches keep one copy per
  format.
- **Never larger, at full size.** A converted image goes out only when it is smaller than the original: an AVIF that
  isn't smaller gives way to WebP, a WebP that isn't smaller to the original. If a conversion fails, the original goes
  out.
- **Resize from the URL.** `?w=640` or `?h=360` keeps the aspect ratio; both together fit the image inside that box.
  An image is never enlarged beyond its original size. Resized images are converted too.
- **Cached for a year.** Converted images are kept for 365 days, at the edge and in browsers. The conversion runs on the
  first request for each format and size; after that the edge answers from its cache.

## Turn it on

In the panel, open **Domains & Rules** for the account and go to the **Optimization** tab:

1. Switch on image optimization for the whole account, or for one delivery rule to start with that rule's paths.
2. Under **Image format**, choose **WebP** or **WebP + AVIF (automatic)**.
3. Purge the images that are already cached, so the next request is converted.

With **WebP + AVIF**, one URL answers every browser as described above. With **WebP** alone, browsers that accept WebP
are redirected (302) to a WebP copy at the same name plus `.webp`, and the others get the original format. The script
follows neither redirect, so in WebP-only mode it shows the 302 for the WebP client.

## Compare the bytes

```sh
git clone https://github.com/cdntr/image-optimization-example
cd image-optimization-example
./scripts/compare-formats.sh https://www.example.com/images/photo.jpg
```

Needs only `sh`, `curl` (7.57 or later) and `awk`. Each variant is requested twice, both times from the edge server
that answered first, so the cache column shows that server's verdict for the first and second request
([`X-Proxy-Cache-MT`](https://cdn.com.tr/en/help/cache-security-purge/cache-status-headers): HIT, MISS, ...).

Real output from cdn.com.tr's own site, which runs on CDNTR with WebP + AVIF (30 November 2026):

```
$ WIDTHS=480 ./scripts/compare-formats.sh https://cdn.com.tr/assets/img/headerpage/invoice.jpg

https://cdn.com.tr/assets/img/headerpage/invoice.jpg
edge server: 185.70.96.9

size     client         status type              bytes  vs base  cache       vary
full     plain          200    image/jpeg        51964   100.0%  HIT->HIT    Accept
full     webp-browser   200    image/webp        25282    48.7%  MISS->HIT   Accept
full     avif-browser   200    image/avif        21052    40.5%  MISS->HIT   Accept
480      plain          200    image/jpeg         7238   100.0%  MISS->HIT   Accept
...
```

The original file on the origin is 463,783 bytes. A plain client (`Accept: */*`, the way curl and many bots ask)
still gets a recompressed JPEG, 51,964 bytes; a WebP browser gets 25,282 and an AVIF browser 21,052, about 4.5% of the
original.

Options, all environment variables:

| Variable | Effect |
|---|---|
| `WIDTHS="320 640"` | Also request each image resized with `?w=320` and `?w=640`. |
| `ORIGIN_URL=https://origin.example.com/images/photo.jpg` | Fetch the untouched original from your origin and show full-size results as a share of it (one image URL at a time). |
| `BUST=1` | Add a unique query parameter so every variant starts as a MISS and you see a fresh conversion. It creates new cache entries and conversions, so use it on your own site. |

### The never-larger rule, live

Small icons are where AVIF's container overhead shows. Our 16×16 favicon:

```
$ ./scripts/compare-formats.sh https://cdn.com.tr/assets/img/favicon.png

size     client         status type              bytes  vs base  cache       vary
full     plain          200    image/png           483   100.0%  HIT->HIT    Accept
full     webp-browser   200    image/webp          306    63.4%  MISS->HIT   Accept
full     avif-browser   200    image/webp          306    63.4%  MISS->HIT   Accept
```

The AVIF came out larger than the original, so the AVIF-capable browser received the WebP instead. The plain client got
a 483-byte optimized PNG in place of the 701-byte original.

## Responsive images with `?w=`

[`examples/responsive.html`](examples/responsive.html) serves one uploaded original at four widths through `srcset`.
The browser picks the width, the edge resizes and picks the format. There is no `<picture>` element and no second
file per format to maintain:

```html
<img src="/images/hero.jpg?w=960"
     srcset="/images/hero.jpg?w=480 480w, /images/hero.jpg?w=960 960w,
             /images/hero.jpg?w=1440 1440w, /images/hero.jpg 2400w"
     sizes="(max-width: 960px) 100vw, 960px"
     width="2400" height="1350" alt="Hero image">
```

## The cache key

Every width is a separate cached object, and every format is a separate variant of it (`Vary: Accept`). Two things
follow:

- **Keep `w` and `h` in the rule's cache key.** The default cache key, the full query string, already does. A rule
  that ignores every query parameter caches one size for all of them, and `?w=480` would get whatever width was
  requested first.
- **Purge as a prefix after you replace an original.** Each query string is its own cache entry, so purging only
  `/images/hero.jpg` leaves `/images/hero.jpg?w=480` cached. A prefix purge of the image path clears the plain URL and
  every size of it:

```sh
cdnctl purge --account <uuid> --path /images/hero.jpg --type prefix
cdnctl purge --account <uuid> --path /images/ --type prefix      # a whole folder
```

The prefix is plain text, so `/images/hero.jpg` also matches `/images/hero.jpg.bak`; that is usually harmless.

[How cache keys and purge interact](https://cdn.com.tr/en/help/cache-security-purge/cache-key-and-purge) has the
details.

## Pitfalls

**1. "It still sends JPEG."** The copy was most likely cached before optimization was switched on: purge it and request
it again. Otherwise check the client: a plain `curl` sends `Accept: */*` and correctly gets the original format.

**2. Testing with one header.** Run the script, or send a browser's `Accept` header yourself. A request without one
tells you nothing about what visitors get.

**3. Comparing against unoptimized originals.** Many originals were never compressed at all, and any converter looks
heroic next to them. To choose between WebP and WebP + AVIF, compare the two formats with each other.

**4. Resizing in HTML only.** A 2400-pixel photo shown in a 300-pixel box still downloads 2400 pixels. Ask the edge for
the size you show.

## Check a whole page

The free [image format checker](https://cdn.com.tr/en/tools/image-format-checker) runs the same comparison for up to
20 images on any page, with no install.

## Links

- Docs: [Image optimization](https://cdn.com.tr/en/help/cache-security-purge/image-optimization) ·
  [Cache status headers](https://cdn.com.tr/en/help/cache-security-purge/cache-status-headers) ·
  [Cache keys and purge](https://cdn.com.tr/en/help/cache-security-purge/cache-key-and-purge)
- Guides: [AVIF vs WebP](https://cdn.com.tr/en/learn/avif-vs-webp) ·
  [Image optimization](https://cdn.com.tr/en/learn/image-optimization)
- Measurement: [AVIF vs WebP: what we measured on real images](https://cdntrhq.substack.com/p/avif-vs-webp-what-we-measured-on)

## License

MIT. See [LICENSE](LICENSE).
