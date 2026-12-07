#!/usr/bin/env bash
# Tests for the static sites' browser headers: the (static_site_headers) and
# (static_page_csp) snippets in apps/orchestrator/orchestrator.caddy.
#
# The test starts the scaffold's Caddy image in Docker with two sites built
# from those snippets, serves a fixture tree from the container's own
# (case-sensitive) file system, and checks every response's headers.
#
#   bash apps/orchestrator/tests/headers.sh
#
# Settings, all optional:
#   CADDY_FILE     the .caddy file holding the snippets (default: this app's)
#   CADDY_IMAGE    the Caddy image to run (default: the scaffold's pin)
#   CHROME         a Chrome or Chromium binary for the content editor test;
#                  the test is skipped when none is found
#   ADMIN_DIR      the content editor's files (a static site's static/admin);
#                  default: vps-static-site-template at ADMIN_REF, cloned
#   ADMIN_REF      the commit of vps-static-site-template to clone
#   SKIP_CMS=1     skip the content editor test
#   CHROME_FLAGS   extra Chrome flags, such as --no-sandbox on a CI runner
#
# Site A imports the scaffold's baseline headers, (static_site_headers) and
# (error_pages), with a dash-style set of its own Cache-Control headers and a
# gated section, as a pasted site block has. Site B is the same site with
# (static_page_csp) added.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app_dir="$(dirname "$here")"
repo_root="$(cd "$app_dir/../.." && pwd)"

# CADDY_FILE tests another copy, such as a server repo's orchestrator.caddy.
caddy_src="${CADDY_FILE:-$app_dir/orchestrator.caddy}"
[[ -f "$caddy_src" ]] || caddy_src="$app_dir/orchestrator.caddy.disabled"

# Same digest as scaffold/docker/caddy.base.yml; read from there when the
# submodule is checked out, so the test runs the Caddy that production runs.
CADDY_IMAGE="${CADDY_IMAGE:-}"
if [[ -z "$CADDY_IMAGE" && -f "$repo_root/scaffold/docker/caddy.base.yml" ]]; then
  CADDY_IMAGE="$(awk '/image: caddy:/ {print $2; exit}' "$repo_root/scaffold/docker/caddy.base.yml")"
fi
CADDY_IMAGE="${CADDY_IMAGE:-caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0}"
ADMIN_REF="${ADMIN_REF:-ad75f1a}"

work="$(mktemp -d)"
container=""
cleanup() {
  [[ -n "$container" ]] && docker rm -f "$container" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

pass=0
fail=0
skip=0
ok()   { pass=$((pass + 1)); }
bad()  { fail=$((fail + 1)); printf 'FAIL: %s\n' "$*"; }
skipped() { skip=$((skip + 1)); printf 'SKIP: %s\n' "$*"; }

# --- the snippets -------------------------------------------------------------
# Print one snippet's definition, counting braces from its opening line.
extract() {
  awk -v name="$1" '
    !on && $0 ~ "^\\(" name "\\)[[:space:]]*\\{" { on = 1 }
    on {
      print
      line = $0
      sub(/#.*/, "", line)
      depth += gsub(/\{/, "{", line) - gsub(/\}/, "}", line)
      if (depth == 0) exit
    }
  ' "$caddy_src"
}

snippets=""
for name in error_pages static_site_headers static_page_csp; do
  body="$(extract "$name")"
  if [[ -z "$body" ]]; then
    bad "snippet ($name) is not defined in ${caddy_src#"$repo_root"/}"
  else
    snippets+="$body"$'\n\n'
  fi
done
if [[ $fail -gt 0 ]]; then
  printf '\n%d passed, %d failed, %d skipped\n' "$pass" "$fail" "$skip"
  exit 1
fi

# --- the fixture site -----------------------------------------------------------
site="$work/site"
mkdir -p "$site"
mk() { mkdir -p "$(dirname "$site/$1")"; printf '%s' "$2" > "$site/$1"; }

page='<!doctype html><html><head><title>page</title></head><body>page</body></html>'
svg='<svg xmlns="http://www.w3.org/2000/svg"><script>document.title="x"</script></svg>'

mk index.html "$page"
mk 404.html '<!doctype html><title>Not found</title><p>FIXTURE-404</p>'
mk about/index.html "$page"
mk page.html "$page"
mk upper.HTML "$page"
mk a.svg.html "$page"
mk folder.svg/index.html "$page"
mk administrator/index.html "$page"
mk admins/index.html "$page"
mk admin.html "$page"
mk members/index.html "$page"
mk members/pic.svg "$svg"
mk pic.svg "$svg"
mk U.SVG "$svg"
mk a.html.svg "$svg"
mk noext '<html><body><script>document.title="x"</script></body></html>'
mk index.xhtml '<html xmlns="http://www.w3.org/1999/xhtml"><body><script>document.title="x"</script></body></html>'
mk schema.xsd '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"/>'
printf '\357\273\277\n\n  %s\n' '<html xmlns="http://www.w3.org/1999/xhtml"><body><script>document.title="x"</script></body></html>' > "$site/grammar.rng"
mk 'trail.svg.' "$svg"
mk data.xml '<?xml version="1.0"?><?xml-stylesheet type="text/xsl" href="list.xsl"?><list/>'
mk page.htm "$page"
mk svgdir/index.txt "$svg"
mk feed.json '{"a":1}'
mk app.webmanifest '{"name":"x"}'
mk sw.js 'self.addEventListener("fetch", () => {});'
mk main.js 'console.log(1);'
mk mod.mjs 'export const a = 1;'
mk style.css 'body{color:red}'
mk pic.png 'PNG'
mk doc.pdf '%PDF-1.4'
mk robots.txt 'User-agent: *'
mk font.woff2 'wOF2'
mk config.yml 'a: 1'
mk notes.csv 'a,b'
mk shell.php '<?php echo 1;'

cms_ok=0
if [[ "${SKIP_CMS:-0}" != 1 ]]; then
  if [[ -n "${ADMIN_DIR:-}" ]]; then
    cp -R "$ADMIN_DIR" "$site/admin" && cms_ok=1
  elif git clone -q --filter=blob:none https://github.com/uppertoe/vps-static-site-template.git "$work/sst" 2>/dev/null \
      && git -C "$work/sst" checkout -q "$ADMIN_REF" 2>/dev/null; then
    cp -R "$work/sst/static/admin" "$site/admin" && cms_ok=1
  fi
fi
if [[ $cms_ok -eq 0 ]]; then
  mk admin/index.html "$page"
  mk admin/config.yml 'backend: {name: test-repo}'
fi
mk images/logo.svg '<svg xmlns="http://www.w3.org/2000/svg"/>'

tar -C "$site" -cf "$work/site.tar" .

# --- the Caddyfile ----------------------------------------------------------------
# The four baseline headers are the ones the scaffold's renderer writes into
# every site block (docker/render-caddy-routes.sh in vps-base-template). The
# Cache-Control lines are the dash site's, which a site block may carry.
site_body() {
  cat <<'EOF'
	header ?Strict-Transport-Security "max-age=31536000; includeSubDomains"
	header ?X-Content-Type-Options nosniff
	header ?Referrer-Policy strict-origin-when-cross-origin
	header ?X-Frame-Options DENY
	import error_pages /srv/site
	root * /srv/site

	@sw path /sw.js
	header @sw Cache-Control "no-cache"
	@plain_asset {
		path_regexp (?i)\.(css|js|mjs|svg|png|jpe?g|webp|avif|gif|ico|webmanifest|woff2?)$
		not path /sw.js
	}
	header @plain_asset Cache-Control "public, max-age=86400"
	@page not path_regexp (?i)\.(css|js|mjs|svg|png|jpe?g|webp|avif|gif|ico|webmanifest|woff2?)$
	header @page Cache-Control "no-cache"

	@protected path /members /members/*
	handle @protected {
		import role_gate "fixture" "user"
		file_server
	}

	handle {
		file_server
	}
EOF
}

{
  printf '{\n\tadmin off\n\tauto_https off\n\tpersist_config off\n}\n\n'
  printf '# A stand-in for the gateway guard: lets every request through.\n(role_gate) {\n\theader +X-Fixture-Gate "{args[0]}"\n}\n\n'
  printf '%s' "$snippets"
  printf 'http://:8081 {\n\timport static_site_headers\n'
  site_body
  printf '}\n\nhttp://:8082 {\n\timport static_site_headers\n\timport static_page_csp\n'
  site_body
  printf '}\n'
} > "$work/Caddyfile"

# --- start Caddy ----------------------------------------------------------------
container="static-headers-test-$$"
docker run -d --name "$container" \
  -p 127.0.0.1::8081 -p 127.0.0.1::8082 \
  -v "$work/Caddyfile:/etc/caddy/Caddyfile:ro" \
  -v "$work/site.tar:/fixture.tar:ro" \
  --entrypoint /bin/sh "$CADDY_IMAGE" \
  -c 'mkdir -p /srv/site && tar -xf /fixture.tar -C /srv/site && exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile' \
  >/dev/null

port_a="$(docker port "$container" 8081 | head -1 | sed 's/.*://')"
port_b="$(docker port "$container" 8082 | head -1 | sed 's/.*://')"
for _ in $(seq 1 50); do
  curl -fsS -o /dev/null "http://127.0.0.1:$port_a/page.html" 2>/dev/null && break
  sleep 0.2
done
if ! curl -fsS -o /dev/null "http://127.0.0.1:$port_a/page.html" 2>/dev/null; then
  docker logs "$container" 2>&1 | tail -30
  bad "Caddy did not start with the snippets"
  printf '\n%d passed, %d failed, %d skipped\n' "$pass" "$fail" "$skip"
  exit 1
fi

# --- helpers ----------------------------------------------------------------------
# fetch SITE PATH: sets status, hdrs (lower-cased names), body.
fetch() {
  local port="$port_a"
  [[ "$1" == B ]] && port="$port_b"
  local out="$work/resp"
  status="$(curl -sS --path-as-is -D "$out.h" -o "$out.b" -w '%{http_code}' "http://127.0.0.1:$port$2")"
  hdrs="$(tr -d '\r' < "$out.h" | awk 'NR > 1 && /:/ { i = index($0, ":"); printf "%s:%s\n", tolower(substr($0, 1, i - 1)), substr($0, i + 1) }')"
  body="$(cat "$out.b")"
}
# hval NAME: every value of header NAME, one per line, trimmed.
hval() { printf '%s\n' "$hdrs" | awk -v n="$1" -F: '$1 == n { sub(/^[^:]*:[[:space:]]*/, ""); print }'; }
hcount() { hval "$1" | grep -c . || true; }
ctype() { hval content-type | head -1 | tr 'A-Z' 'a-z'; }
csp() { hval content-security-policy | tr '\n' '|'; }
# directive NAME: the value of one directive of the (first) policy.
directive() { hval content-security-policy | head -1 | tr ';' '\n' | sed 's/^[[:space:]]*//' | awk -v n="$1" '$1 == n'; }

# lower-cased, percent-decoded path without query
decoded_path() {
  local p="${1%%\?*}"
  printf '%b' "${p//%/\\x}" | tr 'A-Z' 'a-z'
}

# Content types that a browser never runs as a document, whatever the path.
inert_type() {
  case "$1" in
    # application/pdf: Chrome's viewer shows nothing under the sandbox policy
    # (design correction 4), and it runs a PDF's scripts apart from the site.
    application/pdf*|text/plain*|text/css*|image/png*|image/jpeg*|image/gif*|image/webp*|image/avif*|image/x-icon*|image/vnd.microsoft.icon*|font/*|application/font-*|application/json*|application/manifest+json*|text/csv*) return 0 ;;
  esac
  return 1
}

# invariants SITE PATH: checks that hold for every response.
invariants() {
  local site="$1" path="$2" what="$1 $2"
  fetch "$site" "$path"
  local ct; ct="$(ctype)"
  local p; p="$(decoded_path "$path")"

  # 1. nosniff, exactly once, on every response.
  if [[ "$(hcount x-content-type-options)" == 1 && "$(hval x-content-type-options)" == nosniff ]]; then ok
  else bad "$what ($status): X-Content-Type-Options must be sent once as nosniff, got [$(hval x-content-type-options | tr '\n' '|')]"; fi

  # 2. At most one Content-Security-Policy header: two policies are both
  #    enforced, so a second one silently tightens or confuses the first.
  if [[ "$(hcount content-security-policy)" -le 1 ]]; then ok
  else bad "$what: more than one Content-Security-Policy header: $(csp)"; fi

  # Redirects and empty bodies carry no document.
  [[ "$status" =~ ^(301|302|303|307|308|304)$ ]] && return 0
  [[ -z "$body" ]] && return 0

  # 3. A document type that can run script is sandboxed unless it is a page
  #    or a script, by the path that the design names.
  local disp; disp="$(hval content-disposition | tr 'A-Z' 'a-z')"
  if [[ "$ct" == application/octet-stream* && "$disp" == attachment* ]]; then ok; return 0; fi
  if inert_type "$ct"; then ok; return 0; fi
  case "$ct" in
    text/html*)
      if [[ "$(csp)" == *sandbox* ]]; then ok
      elif [[ "$p" == *.html || "$p" == */ ]]; then ok
      else bad "$what: served as $ct without the sandbox policy, but the path is not a page"; fi ;;
    text/javascript*|application/javascript*)
      if [[ "$p" == *.js || "$p" == *.mjs ]]; then ok
      elif [[ "$(csp)" == *sandbox* ]]; then ok
      else bad "$what: served as $ct at a path that is not a script"; fi ;;
    *)
      if [[ "$(csp)" == *sandbox* && "$(csp)" == *"default-src 'none'"* ]]; then ok
      else bad "$what: served as '$ct' without the sandbox policy (CSP: $(csp))"; fi ;;
  esac
}

expect_download() {
  fetch "$1" "$2"
  local disp; disp="$(hval content-disposition | tr 'A-Z' 'a-z')"
  if [[ "$status" == 200 && "$(ctype)" == application/octet-stream* && "$disp" == attachment* && "$(hcount content-type)" == 1 ]]; then ok
  else bad "$1 $2: an unlisted extension must be served once as application/octet-stream with Content-Disposition: attachment (got $status, type [$(hval content-type | tr '\n' '|')], disposition [$disp])"; fi
}

expect_sandboxed() {
  fetch "$1" "$2"
  if [[ "$(csp)" == *sandbox* && "$(csp)" == *"default-src 'none'"* ]]; then ok
  else bad "$1 $2 ($status, $(ctype)): expected the sandbox policy, got [$(csp)]"; fi
}

expect_no_csp() {
  fetch "$1" "$2"
  if [[ "$(hcount content-security-policy)" == 0 ]]; then ok
  else bad "$1 $2: expected no Content-Security-Policy, got [$(csp)]"; fi
}

expect_page_csp() {
  fetch "$1" "$2"
  local c; c="$(csp)"
  local missing=""
  # frame-ancestors 'none' keeps today's X-Frame-Options DENY behaviour
  # (design correction 5); only the content editor at /admin/ uses 'self'.
  for d in "script-src 'self'" "object-src 'none'" "base-uri 'none'" "frame-ancestors 'none'"; do
    [[ "$c" == *"$d"* ]] || missing+="[$d] "
  done
  if [[ -z "$missing" && "$c" != *sandbox* ]]; then ok
  else bad "$1 $2 ($status): the page policy is missing ${missing:-nothing} or is sandboxed: [$c]"; fi
}

# --- 1. every path, both sites: the invariants ----------------------------------
paths=(
  / /index.html /about/ /about /page.html /upper.HTML /a.svg.html /folder.svg/ /folder.svg
  /pic.svg '/pic.svg?x=.html' '/pic.svg?.html' '/pic.svg?x=.js' /pic.svg/ '/pic.svg/.' '/pic.svg/x.html'
  /pic%2esvg /pic%2Esvg /pic.sv%67 '/pic%2esvg?.html' /%70ic.svg '/./pic.svg' '//pic.svg' '/about/../pic.svg'
  /U.SVG /u.svg /PIC.SVG /a.html.svg /noext /index.xhtml /schema.xsd /grammar.rng '/trail.svg.' '/trail.svg%2e'
  '/pic.svg.' /data.xml /page.htm /svgdir/ /svgdir/index.txt /members/ /members/pic.svg '/members/pic.svg?.html'
  /feed.json /app.webmanifest /sw.js /main.js /mod.mjs /style.css /pic.png /doc.pdf /robots.txt /font.woff2
  /config.yml /notes.csv /shell.php /admin/ /admin/config.yml /admin.html /administrator/ /images/logo.svg
  /missing.svg /missing.html /missing/ /missing.xsd /missing '/pic.svg%00.js' '/pic.svg%3f.html' '/pic.svg%23.html'
)
for s in A B; do
  for p in "${paths[@]}"; do invariants "$s" "$p"; done
done

# --- 2. the sandbox policy, by the design's path rule ------------------------------
for s in A B; do
  for p in /pic.svg '/pic.svg?x=.html' '/pic.svg?x=.js' /pic%2esvg /pic.sv%67 /U.SVG /a.html.svg /data.xml \
           /members/pic.svg /images/logo.svg /feed.json /app.webmanifest /style.css /pic.png \
           /robots.txt /font.woff2 /page.htm /config.yml /notes.csv; do
    expect_sandboxed "$s" "$p"
  done
done

# --- 3. downloads for extensions outside the allowlist -----------------------------
# YAML, CSV and TOML are on the allowlist (design correction 3), as data files
# the static site template accepts; they are sandboxed above instead.
for s in A B; do
  for p in /noext /index.xhtml /schema.xsd /grammar.rng '/trail.svg.' /shell.php; do
    expect_download "$s" "$p"
  done
done

# --- 4. pages and scripts keep working -----------------------------------------
for p in / /index.html /about/ /page.html /a.svg.html /folder.svg/ /members/; do
  fetch A "$p"
  if [[ "$status" == 200 && "$(ctype)" == text/html* && "$(csp)" != *sandbox* ]]; then ok
  else bad "A $p: a page must be served as text/html without the sandbox policy (got $status, $(ctype), [$(csp)])"; fi
done
for s in A B; do
  # A service worker runs under the policy sent with its own script, so it
  # must get none; nor may any other script.
  for p in /sw.js /main.js /mod.mjs /doc.pdf; do expect_no_csp "$s" "$p"; done
  fetch "$s" /sw.js
  if [[ "$(hval cache-control)" == no-cache ]]; then ok
  else bad "$s /sw.js: the site's own Cache-Control was lost: [$(hval cache-control | tr '\n' '|')]"; fi
  fetch "$s" /pic.svg
  if [[ "$(hval cache-control)" == "public, max-age=86400" && "$(ctype)" == image/svg+xml* ]]; then ok
  else bad "$s /pic.svg: the site's Cache-Control or the SVG type was changed: [$(hval cache-control)] [$(ctype)]"; fi
  fetch "$s" /members/
  if [[ -n "$(hval x-fixture-gate)" ]]; then ok
  else bad "$s /members/: the gated handle did not run"; fi
done

# --- 5. the page policy on site B, and only there ---------------------------------
for p in / /index.html /about/ /page.html /folder.svg/ /members/ /administrator/ /admins/ /admin.html; do
  expect_page_csp B "$p"
done
for p in / /page.html /about/; do
  fetch A "$p"
  if [[ "$(csp)" != *"script-src"* ]]; then ok
  else bad "A $p: the page policy is opt-in, but site A sent [$(csp)]"; fi
done
# Any loosening for the content editor stays on /admin/ itself.
for p in / /page.html /about/ /administrator/ /admins/ /admin.html /members/; do
  fetch B "$p"
  c="$(csp)"
  sc="$(directive script-src)"
  if [[ "$c" != *unsafe-eval* && "$c" != *blob:* && "$sc" != *unsafe-inline* ]]; then ok
  else bad "B $p: the content editor's allowances leak outside /admin/: [$c]"; fi
done
fetch B /admin/
c="$(csp)"
for d in "object-src 'none'" "base-uri 'none'" "frame-ancestors 'self'"; do
  if [[ "$c" == *"$d"* ]]; then ok; else bad "B /admin/: the editor's policy lost [$d]: [$c]"; fi
done
sc="$(directive script-src)"
if [[ "$sc" == "script-src "* && "$sc" != *" *"* && "$sc" != *"https:"* && "$sc" != *"http:"* && "$sc" != *"data:"* ]]; then ok
else bad "B /admin/: the editor's script-src must stay narrow: [$c]"; fi

# --- 5b. the editor's eval allowance is on /admin/ pages and nowhere else ------
# The owner's decision: /admin/ alone may run eval, for the content editor;
# every other response, on either site, must not allow it.
for s in A B; do
  for p in "${paths[@]}" /admin/index.html '/admin/?x=1' /admin /admin/config.yml /admin/missing/; do
    fetch "$s" "$p"
    c="$(csp)"
    dp="$(decoded_path "$p")"
    if [[ "$s" == B && ( "$dp" == /admin/ || "$dp" == /admin/index.html ) && "$status" == 200 ]]; then
      if [[ "$(directive script-src)" == "script-src 'self' 'unsafe-eval'" ]]; then ok
      else bad "B $p: the content editor's page must allow eval, and only that: [$c]"; fi
    elif [[ "$c" == *unsafe-eval* ]]; then
      bad "$s $p ($status): eval is allowed outside the content editor's pages: [$c]"
    else ok; fi
  done
done

# --- 6. error pages -------------------------------------------------------------
for s in A B; do
  for p in /missing.svg /missing.html /missing/ /missing.xsd /missing /members/missing.svg; do
    fetch "$s" "$p"
    disp="$(hval content-disposition | tr 'A-Z' 'a-z')"
    if [[ "$status" == 404 && "$body" == *FIXTURE-404* && "$(ctype)" == text/html* && "$disp" != attachment* ]]; then ok
    else bad "$s $p: expected the site's 404 page as text/html, not a download (got $status, [$(ctype)], disposition [$disp], body ${#body} bytes)"; fi
  done
done
for p in /missing.html /missing/; do expect_page_csp B "$p"; done

# --- 7. the content editor in a browser (optional) ------------------------------
find_chrome() {
  local c
  for c in "${CHROME:-}" "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
           "$(command -v chromium 2>/dev/null || true)" "$(command -v chromium-browser 2>/dev/null || true)" \
           "$(command -v google-chrome 2>/dev/null || true)"; do
    [[ -n "$c" && -x "$c" ]] && { printf '%s' "$c"; return 0; }
  done
  return 1
}
if [[ "${SKIP_CMS:-0}" == 1 ]]; then
  skipped "content editor test (SKIP_CMS=1)"
elif [[ $cms_ok -eq 0 ]]; then
  skipped "content editor test (no admin files: set ADMIN_DIR or allow the clone)"
elif ! chrome="$(find_chrome)"; then
  skipped "content editor test (no Chrome; set CHROME)"
else
  prof="$work/chrome-profile"
  mkdir -p "$prof"
  # CHROME_FLAGS adds flags, such as --no-sandbox on a CI runner whose kernel
  # does not let Chrome build its own sandbox; the page is a local fixture.
  # shellcheck disable=SC2086
  dom="$("$chrome" ${CHROME_FLAGS:-} --headless=new --disable-gpu --no-first-run --no-default-browser-check \
          --user-data-dir="$prof" --enable-logging=stderr --v=0 --virtual-time-budget=10000 \
          --dump-dom "http://127.0.0.1:$port_b/admin/" 2>"$work/chrome.log" || true)"
  if grep -qi "content security policy\|refused to" "$work/chrome.log"; then
    bad "B /admin/: the browser reported a policy violation: $(grep -i 'content security policy\|refused to' "$work/chrome.log" | head -3)"
  else ok; fi
  if [[ "$dom" == *"with GitHub"* ]]; then ok
  else
    bad "B /admin/: the content editor did not reach its sign-in screen under the page policy"
    printf '  page text: %s\n' "$(printf '%s' "$dom" | sed 's/<[^>]*>/ /g' | tr -s ' \n' ' ' | cut -c1-300)"
    printf '  browser log: %s\n' "$(grep -iv 'gpu\|dbus\|fontconfig' "$work/chrome.log" | tail -5 | tr '\n' '|' | cut -c1-600)"
  fi
fi

printf '\n%d passed, %d failed, %d skipped\n' "$pass" "$fail" "$skip"
[[ $fail -eq 0 ]]
