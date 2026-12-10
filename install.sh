#!/usr/bin/env bash
# CS:S v34 base installer (Linux). ./install.sh --help
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="${ROOT}/manifest/sources.json"

# ---- defaults ---------------------------------------------------------------
DIR="${PWD}/css34"
CACHE_DIR=""
SERVER_SOURCE="auto"     # auto | mirror | rom4s | skip
SM_SOURCE=""             # ours | rom4s | myarena | none   (empty = manifest default)
SM_LINE=""               # ours only (empty = manifest default)
SM_PINNED=0              # ours: 1 = skip the line pointer, pinned tags only
METAMOD="default"        # ours: default | legacy (lines with a legacy Metamod build)
PATCHES="bufferfix,steamclient,hidecmds"
VALVE_RC="auto"          # auto | stock | debian9 | minimal
PLUGINS="smac,protectcmds,basecommands"
SMAC_MODE="auto"         # auto | compile | prebuilt
INSTALL_DEPS=0
SMOKE=0
ASSUME_YES=0
PORT=27015
HOSTNAME_CFG="CS:S v34 server"
RCON_PASSWORD=""
FORCE=0

ALL_PATCHES="bufferfix steamclient steamdeny lanfix hidecmds logonmsg staticprop botbuyzone"
ALL_PLUGINS="smac protectcmds basecommands"

usage() {
  cat <<EOF
CS:S v34 base installer (Linux)

Usage: $0 [options]

Server:
  --dir DIR             install directory (default: ./css34)
  --server-source SRC   auto (mirror, then rom4s) | mirror | rom4s | skip
                        skip = install addons/patches into an existing --dir
  --cache DIR           download cache (default: DIR/.cache)
  --force               wipe an existing non-empty --dir before installing

Patches (--patch LIST, comma separated, or all / none;
default: bufferfix,steamclient,hidecmds):
  bufferfix     engine_*.so + server_i486.so: memcpy -> memmove (hangs,
                'Unknown command ":"', 'Incorrect price blob version!')
  steamclient   steamclient_i486.so: mute 'Assertion Failed: !"Implement me!"'
  steamdeny     engine: don't kick on Steam deny NoLicense / ConnectionLost /
                ConnectionError / ValidationStalled (GoDtm666)
  lanfix        engine: accept internet clients with sv_lan 1 (GoDtm666)
  hidecmds      engine: clients can't run status / ping (console, rcon keep them)
  logonmsg      engine: mute 'Could not establish connection to Steam servers.'
  staticprop    engine: mute 'SOLID_VPHYSICS static prop with no vphysics model!'
  botbuyzone    server_i486.so: mute 'bot spawned outside of a buy zone'
  --valve-rc V          auto | stock | debian9 | minimal
                        auto = debian9 with bufferfix, minimal without

SourceMod + Metamod:
  --sm SRC              ours (default) | rom4s | myarena | none
  --sm-line LINE        for --sm ours: $(manifest_lines | tr '\n' ' ')
                        (default: $(manifest_get sourcemod.ours.default_line))
                        takes the line's smoke-tested pointer release, else the
                        pinned tags from manifest/sources.json
  --sm-pinned           for --sm ours: pinned tags only, skip the line pointer
  --metamod MM          for --sm ours: default | legacy (default: default)
                        legacy = the line's older Metamod build; only
                        sm11-oldstable has one: MM 1.10.7 (metamod.1.ep1,
                        SourceMod's 1.ep1 core, no DHooks) instead of MM 1.12
                        (metamod.2.ep1 + DHooks; old PLAPI 7-12 Metamod
                        plugins still load through its legacy bridge)

Plugins:
  --plugins LIST        smac,protectcmds,basecommands | all | none (default: all three)
                        protectcmds: ProtectCMDS extension (fmu1337 fork of WeSTManCoder's)
                        (client command flood/exploit filter)
                        basecommands: stock plugin rebuilt without sm_execcfg,
                        admin-menu kick asks for a reason
  --smac-mode MODE      auto (compile, fall back to prebuilt) | compile | prebuilt

Other:
  --port N              port in start-server.sh (default: 27015)
  --hostname NAME       hostname in server.cfg
  --rcon PASS           rcon_password in server.cfg
  --deps                install 32-bit runtime packages (apt/dnf, needs root)
  --deps-only           only install the packages, then exit
  --smoke               boot the server once and check MM/SM/plugins
  -y, --yes             no interactive menu
  -h, --help
EOF
}

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required (try --deps)"; }

# manifest_get a.b.c -> value (empty when missing/null)
manifest_get() {
  python3 -I - "${MANIFEST}" "$1" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    if isinstance(v, list):
        v = v[int(k)]
    elif isinstance(v, dict) and k in v:
        v = v[k]
    else:
        sys.exit(0)
if v is None:
    sys.exit(0)
print(v if not isinstance(v, bool) else str(v).lower())
PY
}

# manifest_releases LINE -> "tag sm mm mm_legacy" lines
manifest_releases() {
  python3 -I - "${MANIFEST}" "$1" <<'PY'
import json, sys
line = json.load(open(sys.argv[1]))["sourcemod"]["ours"]["lines"].get(sys.argv[2])
for r in (line or {}).get("releases", []):
    print(r["tag"], r["sm"], r["mm"], r.get("mm_legacy") or "-")
PY
}

# manifest_hotfixes LINE -> "path sha256 url" lines
manifest_hotfixes() {
  python3 -I - "${MANIFEST}" "$1" <<'PY'
import json, sys
line = json.load(open(sys.argv[1]))["sourcemod"]["ours"]["lines"].get(sys.argv[2]) or {}
for h in line.get("hotfixes", []):
    print(h["path"], h["sha256"], h["url"])
PY
}

# line_has_legacy_mm LINE -> success when a pinned release of LINE has mm_legacy
line_has_legacy_mm() {
  manifest_releases "$1" | awk '$4 != "-" { found = 1 } END { exit !found }'
}

manifest_lines() {
  python3 -I - "${MANIFEST}" <<'PY'
import json, sys
print("\n".join(json.load(open(sys.argv[1]))["sourcemod"]["ours"]["lines"]))
PY
}

# manifest_server_files linux -> "name sha256" lines
manifest_server_files() {
  python3 -I - "${MANIFEST}" "$1" <<'PY'
import json, sys
for f in json.load(open(sys.argv[1]))["server"][sys.argv[2]]:
    print(f["name"], f.get("sha256") or "-")
PY
}

has_item() { [[ ",$1," == *",$2,"* ]]; }

normalize_list() { # value all-items
  case "$1" in
    all) echo "${2// /,}" ;;
    none|"") echo "" ;;
    *) echo "$1" ;;
  esac
}

# ---- downloads --------------------------------------------------------------
curl_get() { # url out
  local auth=()
  if [[ -n "${GITHUB_TOKEN:-}" && "$1" == https://github.com/* ]]; then
    auth=(-H "Authorization: token ${GITHUB_TOKEN}")
  fi
  curl -fsSL --retry 3 --retry-delay 3 --connect-timeout 20 "${auth[@]}" -o "$2" "$1"
}

check_sha() { # file sha|-
  [[ "$2" == "-" || -z "$2" ]] && return 0
  local got
  got="$(sha256sum "$1" | cut -d' ' -f1)"
  [[ "${got}" == "$2" ]] || { warn "sha256 mismatch for $(basename "$1"): ${got}"; return 1; }
}

# fetch out sha url [url...] -> first URL that works, cached in CACHE_DIR
fetch() {
  local out="$1" sha="$2"; shift 2
  if [[ -s "${out}" ]] && check_sha "${out}" "${sha}"; then
    echo "    cached $(basename "${out}")"
    return 0
  fi
  local url
  for url in "$@"; do
    echo "    $(basename "${out}") <- ${url}"
    if curl_get "${url}" "${out}.part" && check_sha "${out}.part" "${sha}"; then
      mv -f "${out}.part" "${out}"
      return 0
    fi
    rm -f "${out}.part"
    warn "failed: ${url}"
  done
  return 1
}

unpack() { # archive dest
  mkdir -p "$2"
  case "$1" in
    *.tar.gz|*.tgz) tar -xzf "$1" -C "$2" ;;
    *.zip) unzip -qo "$1" -d "$2" || [[ $? -eq 1 ]] ;;  # 1 = warnings ('\' separators)
    *) die "unknown archive type: $1" ;;
  esac
}

# ---- steps ------------------------------------------------------------------
install_deps() {
  [[ "$(id -u)" == 0 ]] || die "--deps needs root"
  . /etc/os-release
  case " ${ID:-} ${ID_LIKE:-} " in
    *" debian "*|*" ubuntu "*)
      dpkg --add-architecture i386
      apt-get update -y
      local pkgs=(curl unzip python3 ca-certificates lib32gcc-s1 lib32stdc++6 lib32z1 libc6-i386 libstdc++6:i386 zlib1g:i386)
      apt-get install -y "${pkgs[@]}" || apt-get install -y "${pkgs[@]/lib32gcc-s1/lib32gcc1}"
      ;;
    *" rhel "*|*" fedora "*|*" centos "*|*" rocky "*|*" almalinux "*)
      (command -v dnf >/dev/null && dnf -y install curl unzip python3 glibc.i686 libstdc++.i686 zlib.i686) ||
        yum -y install curl unzip python3 glibc.i686 libstdc++.i686 zlib.i686
      ;;
    *) die "unsupported distro for --deps: ${ID:-unknown}; install 32-bit glibc/libstdc++/zlib manually" ;;
  esac
}

install_server() {
  if [[ -d "${DIR}" && -n "$(ls -A "${DIR}" 2>/dev/null | grep -v '^\.cache$' || true)" ]]; then
    [[ "${FORCE}" == 1 ]] || die "${DIR} is not empty (use --force to wipe it, or --server-source skip)"
    log "Wiping ${DIR}"
    find "${DIR}" -mindepth 1 -maxdepth 1 ! -name .cache -exec rm -rf {} +
  fi
  mkdir -p "${DIR}"

  local mirror rom4s name sha urls
  mirror="$(manifest_get server.mirror_release)"
  rom4s="$(manifest_get server.rom4s)"
  log "Server files (${SERVER_SOURCE})"
  while read -r name sha; do
    case "${SERVER_SOURCE}" in
      mirror) urls=("${mirror}/${name}") ;;
      rom4s)  urls=("${rom4s}/${name}") ;;
      *)      urls=("${mirror}/${name}" "${rom4s}/${name}") ;;
    esac
    fetch "${CACHE_DIR}/${name}" "${sha}" "${urls[@]}" || die "could not download ${name}"
    unpack "${CACHE_DIR}/${name}" "${DIR}"
  done < <(manifest_server_files linux)

  chmod +x "${DIR}"/srcds_* "${DIR}"/*.sh 2>/dev/null || true
  [[ -f "${DIR}/cstrike/bin/server_i486.so" ]] || die "server tree looks incomplete (no cstrike/bin/server_i486.so)"
}

apply_binary_patches() {
  local only=() p
  for p in ${PATCHES//,/ }; do only+=("${p}"); done
  [[ ${#only[@]} -eq 0 ]] && return 0
  log "Binary patches: ${only[*]}"
  python3 -I "${ROOT}/patches/srcds_patch.py" "${DIR}" --only "$(IFS=,; echo "${only[*]}")" \
    || die "binary patch failed (see above)"
}

install_valve_rc() {
  local mode="${VALVE_RC}"
  if [[ "${mode}" == auto ]]; then
    if has_item "${PATCHES}" bufferfix; then mode=debian9; else mode=minimal; fi
  fi
  [[ "${mode}" == stock ]] && return 0
  log "valve.rc: ${mode}"
  mkdir -p "${DIR}/cstrike/cfg"
  [[ -f "${DIR}/cstrike/cfg/valve.rc" && ! -f "${DIR}/cstrike/cfg/valve.rc.orig" ]] &&
    cp -f "${DIR}/cstrike/cfg/valve.rc" "${DIR}/cstrike/cfg/valve.rc.orig"
  cp -f "${ROOT}/configs/valve-${mode}.rc" "${DIR}/cstrike/cfg/valve.rc"
}

write_sourcemod_vdf() {
  mkdir -p "${DIR}/cstrike/addons/metamod"
  [[ -f "${DIR}/cstrike/addons/metamod/sourcemod.vdf" ]] && return 0
  cat >"${DIR}/cstrike/addons/metamod/sourcemod.vdf" <<'EOF'
"Metamod Plugin"
{
	"alias"		"sourcemod"
	"file"		"addons/sourcemod/bin/sourcemod_mm"
}
EOF
}

# sums_get SUMS NAME -> sha256 of NAME in a sha256sum file ("-" when absent)
sums_get() {
  [[ -s "$1" ]] && awk -v n="$2" '{ f = $2; sub(/^\*/, "", f) } f == n { print $1; found = 1 } END { if (!found) print "-" }' "$1" || echo -
}

# Our packages from the line-<line> pointer. Prints "mm.tar.gz sm.tar.gz".
fetch_ours_pointer() {
  local ptr tmp tag sums mm sm mm_asset=mmsource-css34-linux.tar.gz mm_key=mmsource_url
  if [[ "${METAMOD}" == legacy ]]; then
    mm_asset=mmsource-legacy-css34-linux.tar.gz; mm_key=mmsource_legacy_url
  fi
  ptr="$(manifest_get sourcemod.ours.release)/$(manifest_get sourcemod.ours.pointer_prefix)${SM_LINE}"
  tmp="$(mktemp -d)"
  if ! curl_get "${ptr}/lines.json" "${tmp}/lines.json" 2>/dev/null; then
    warn "no line pointer ${ptr##*/} yet; using the pinned releases" ; rm -rf "${tmp}"; return 1
  fi
  tag="$(python3 -I - "${tmp}/lines.json" "${SM_LINE}" "${mm_key}" <<'PY2'
import json, sys
e = json.load(open(sys.argv[1])).get(sys.argv[2]) or {}
if e.get("tag") and e.get("smoke") == "pass" and e.get(sys.argv[3]):
    print(e["tag"])
PY2
)"
  if [[ -z "${tag}" ]] || ! curl_get "${ptr}/SHA256SUMS" "${tmp}/SHA256SUMS"; then
    warn "line pointer ${ptr##*/} has no smoke-passed build; using the pinned releases"; rm -rf "${tmp}"; return 1
  fi
  sums="${tmp}/SHA256SUMS"
  mm="${CACHE_DIR}/ours-${tag}-${mm_asset}"
  sm="${CACHE_DIR}/ours-${tag}-sourcemod-css34-linux.tar.gz"
  if fetch "${mm}" "$(sums_get "${sums}" "${mm_asset}")" "${ptr}/${mm_asset}" >&2 &&
     fetch "${sm}" "$(sums_get "${sums}" sourcemod-css34-linux.tar.gz)" "${ptr}/sourcemod-css34-linux.tar.gz" >&2; then
    echo "    ${ptr##*/} -> ${tag}" >&2
    rm -rf "${tmp}"
    echo "${mm} ${sm}"
    return 0
  fi
  rm -rf "${tmp}"
  warn "line pointer ${ptr##*/} did not download; using the pinned releases"
  return 1
}

# Our packages, pinned tags from the manifest: the first release whose files download.
fetch_ours_pinned() {
  local base tag smn mmn mml sums mm sm
  base="$(manifest_get sourcemod.ours.release)"
  sums="$(mktemp)"
  while read -r tag smn mmn mml; do
    if [[ "${METAMOD}" == legacy ]]; then
      [[ "${mml}" == - ]] && continue
      mmn="${mml}"
    fi
    curl_get "${base}/${tag}/SHA256SUMS" "${sums}" 2>/dev/null || : >"${sums}"   # older tags have none
    mm="${CACHE_DIR}/ours-${tag}-${mmn}-linux.tar.gz"
    sm="${CACHE_DIR}/ours-${tag}-${smn}-linux.tar.gz"
    if fetch "${mm}" "$(sums_get "${sums}" "${mmn}-linux.tar.gz")" "${base}/${tag}/${mmn}-linux.tar.gz" >&2 &&
       fetch "${sm}" "$(sums_get "${sums}" "${smn}-linux.tar.gz")" "${base}/${tag}/${smn}-linux.tar.gz" >&2; then
      echo "    release ${tag}" >&2
      rm -f "${sums}"
      echo "${mm} ${sm}"
      return 0
    fi
    warn "release ${tag} is not downloadable, trying the next one"
  done < <(manifest_releases "${SM_LINE}")
  rm -f "${sums}"
  return 1
}

# --metamod legacy needs a metamod.1.ep1 build. Prints the version.
check_ours_metamod() {
  [[ -f "$1" ]] || { warn "Metamod package has no css34-package.json"; return 0; }   # older tags
  local got
  got="$(python3 -I - "$1" "${METAMOD}" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
binary = m.get("metamod_binary", "")
if sys.argv[2] == "legacy" and binary != "metamod.1.ep1":
    sys.exit("--metamod legacy got a %s build" % (binary or "unknown"))
print("Metamod %s (%s%s)" % (m.get("mm_version", "?"), binary or "?",
      ", legacy plugin bridge" if m.get("legacy_bridge") else ""))
PY
)" || die "unexpected Metamod package"
  echo "    ${got}"
}

# Hotfix files of the line, laid over the packages.
install_ours_hotfixes() {
  local cs="${DIR}/cstrike" path sha url cached
  while read -r path sha url; do
    [[ "${path}" == addons/sourcemod/gamedata/*.games/custom/*.txt && "${path}" != *..* ]] ||
      die "unexpected hotfix path ${path}"
    [[ "${sha}" =~ ^[0-9a-f]{64}$ ]] || die "hotfix ${path##*/} has no sha256"
    cached="${CACHE_DIR}/hotfix-${sha:0:12}-${path##*/}"
    fetch "${cached}" "${sha}" "${url}" || die "could not download hotfix ${path##*/}"
    install -D -m 644 "${cached}" "${cs}/${path}"
    echo "    hotfix ${path#addons/sourcemod/}"
  done < <(manifest_hotfixes "${SM_LINE}")
}

install_sourcemod() {
  [[ "${SM_SOURCE}" == none ]] && return 0
  local cs="${DIR}/cstrike" mm_url sm_url
  log "Metamod + SourceMod: ${SM_SOURCE}${SM_LINE:+ (${SM_LINE}, Metamod ${METAMOD})}"
  rm -rf "${cs}/addons/metamod" "${cs}/addons/metamod.vdf" "${cs}/addons/sourcemod"

  case "${SM_SOURCE}" in
    ours)
      [[ -n "$(manifest_releases "${SM_LINE}")" ]] || die "unknown --sm-line ${SM_LINE}"
      local pkgs
      if [[ "${SM_PINNED}" == 0 ]] && pkgs="$(fetch_ours_pointer)"; then
        :
      else
        pkgs="$(fetch_ours_pinned)" || die "no downloadable release for --sm-line ${SM_LINE}"
      fi
      local mm_pkg sm_pkg
      read -r mm_pkg sm_pkg <<<"${pkgs}"
      unpack "${mm_pkg}" "${cs}"
      unpack "${sm_pkg}" "${cs}"
      mm_url=""   # already unpacked
      check_ours_metamod "${cs}/addons/metamod/css34-package.json"
      install_ours_hotfixes
      ;;
    rom4s)
      mm_url="$(manifest_get sourcemod.rom4s.linux.mm)"
      sm_url="$(manifest_get sourcemod.rom4s.linux.sm)"
      ;;
    myarena)
      local url tmp
      url="$(manifest_get sourcemod.myarena.linux.bundle)"
      fetch "${CACHE_DIR}/myarena-$(basename "${url}")" - "${url}" || die "could not download the myarena bundle"
      tmp="$(mktemp -d)"
      unpack "${CACHE_DIR}/myarena-$(basename "${url}")" "${tmp}"
      # The bundle may be rooted at addons/, cstrike/ or a wrapper directory.
      local addons
      addons="$(find "${tmp}" -type d -name addons -path '*addons' | awk '{print length, $0}' | sort -n | head -n1 | cut -d' ' -f2-)"
      [[ -n "${addons}" && -d "${addons}/sourcemod" ]] || die "unexpected myarena bundle layout"
      mkdir -p "${cs}"
      cp -a "$(dirname "${addons}")/." "${cs}/"
      rm -rf "${tmp}"
      ;;
    *) die "unknown --sm ${SM_SOURCE}" ;;
  esac

  if [[ -n "${mm_url:-}" ]]; then
    fetch "${CACHE_DIR}/${SM_SOURCE}-$(basename "${mm_url}")" - "${mm_url}" || die "could not download Metamod"
    fetch "${CACHE_DIR}/${SM_SOURCE}-$(basename "${sm_url}")" - "${sm_url}" || die "could not download SourceMod"
    unpack "${CACHE_DIR}/${SM_SOURCE}-$(basename "${mm_url}")" "${cs}"
    unpack "${CACHE_DIR}/${SM_SOURCE}-$(basename "${sm_url}")" "${cs}"
  fi

  [[ -f "${cs}/addons/metamod.vdf" ]] || die "metamod.vdf missing after install"
  [[ -d "${cs}/addons/sourcemod/bin" ]] || die "SourceMod missing after install"
  write_sourcemod_vdf
  # SourceMod's updater switch is "DisableAutoUpdate" (our packages already ship "yes").
  sed -i 's/"DisableAutoUpdate"\([[:space:]]*\)"no"/"DisableAutoUpdate"\1"yes"/' "${cs}/addons/sourcemod/configs/core.cfg" 2>/dev/null || true
  find "${cs}/addons" -name '*.so' -exec chmod +x {} + 2>/dev/null || true
  chmod +x "${cs}/addons/sourcemod/scripting/spcomp"* 2>/dev/null || true

  # SM 1.12+ geoip.ext reads GeoIP2 *.mmdb (not shipped in the packages).
  local geo="${cs}/addons/sourcemod/configs/geoip"
  if [[ -f "${cs}/addons/sourcemod/extensions/geoip.ext.so" && ! -f "${geo}/GeoIP.dat" ]] &&
     ! ls "${geo}"/*.mmdb >/dev/null 2>&1; then
    mkdir -p "${geo}"
    if fetch "${CACHE_DIR}/GeoLite2-Country.mmdb" - "$(manifest_get geoip2)"; then
      cp -f "${CACHE_DIR}/GeoLite2-Country.mmdb" "${geo}/"
    else
      warn "no GeoIP2 database; geoip.ext (and SMAC core) may fail to load"
    fi
  fi
}

install_smac() {
  local sm="${DIR}/cstrike/addons/sourcemod"
  [[ -d "${sm}" ]] || { warn "SMAC needs SourceMod; skipped"; return 0; }
  log "SMAC (${SMAC_MODE})"
  local url src tmp
  url="$(manifest_get plugins.smac.archive)"
  fetch "${CACHE_DIR}/smac_v34.tar.gz" - "${url}" || die "could not download SMAC"
  tmp="$(mktemp -d)"
  tar -xzf "${CACHE_DIR}/smac_v34.tar.gz" -C "${tmp}"
  src="${tmp}/$(manifest_get plugins.smac.dir)"
  [[ -d "${src}/addons/sourcemod" ]] || die "unexpected SMAC archive layout"

  local compiled=0
  if [[ "${SMAC_MODE}" != prebuilt ]]; then
    local spcomp="${sm}/scripting/spcomp"
    if [[ -x "${spcomp}" ]] && SPCOMP="${spcomp}" SM_INCLUDE="${sm}/scripting/include" \
         OUT_DIR="${src}/addons/sourcemod/plugins" bash "${src}/scripts/compile-all.sh" >"${tmp}/compile.log" 2>&1; then
      compiled=1
      echo "    compiled with $("${spcomp}" 2>&1 | head -n1 || true)"
    else
      [[ "${SMAC_MODE}" == compile ]] && { cat "${tmp}/compile.log" >&2; die "SMAC compile failed"; }
      warn "SMAC compile failed, using prebuilt .smx from the repo (log: ${CACHE_DIR}/smac-compile.log)"
      cp -f "${tmp}/compile.log" "${CACHE_DIR}/smac-compile.log" 2>/dev/null || true
      # compile-all.sh may have left partial output; restore the repo's .smx
      rm -rf "${src}"
      tar -xzf "${CACHE_DIR}/smac_v34.tar.gz" -C "${tmp}"
    fi
  fi

  cp -a "${src}/addons/sourcemod/." "${sm}/"
  # smac_v34 no longer ships cfg/ (the plugins write cfg/sourcemod/smac*.cfg themselves)
  if [[ -d "${src}/cfg" ]]; then
    mkdir -p "${DIR}/cstrike/cfg"
    cp -a "${src}/cfg/." "${DIR}/cstrike/cfg/"
  fi
  [[ -d "${src}/materials" ]] && cp -a "${src}/materials" "${DIR}/cstrike/"
  rm -rf "${tmp}"
  echo "    $(ls "${sm}/plugins"/smac*.smx | wc -l) SMAC plugins (compiled=${compiled})"
}

install_protectcmds() {
  local sm="${DIR}/cstrike/addons/sourcemod" src="${ROOT}/extras/protectcmds"
  [[ -d "${sm}" ]] || { warn "ProtectCMDS needs SourceMod; skipped"; return 0; }
  log "ProtectCMDS"
  # SM 1.13 loads extension API >= 9, 1.11/1.12 <= 8
  local api=api7 url range lo hi
  if [[ -f "${sm}/css34-package.json" ]]; then
    range="$(python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m.get("extension_api_min", 1), m["extension_api"])' "${sm}/css34-package.json")"
    read -r lo hi <<<"${range}"
    if (( lo <= 9 && 9 <= hi )); then api=api9
    elif (( lo <= 7 && 7 <= hi )); then api=api7
    else die "no ProtectCMDS build for extension API ${lo}..${hi}"; fi
  elif grep -aqE '1\.1[3-9]\.0\.[0-9]' "${sm}/bin/sourcemod.logic.so" 2>/dev/null; then
    api=api9
  fi
  url="$(manifest_get "plugins.protectcmds.ext_${api}")"
  fetch "${CACHE_DIR}/$(basename "${url}")" - "${url}" || die "could not download ProtectCMDS"
  install -m 755 "${CACHE_DIR}/$(basename "${url}")" "${sm}/extensions/protectcmds.ext.so"
  echo "    $(basename "${url}")"
  : >"${sm}/extensions/protectcmds.autoload"   # nothing #includes it, load it anyway
  mkdir -p "${sm}/data/protectcmds"
  # keep a config the admin already edited
  [[ -f "${sm}/data/protectcmds/protectcmds.ini" ]] || cp "${src}/protectcmds.ini" "${sm}/data/protectcmds/"
  [[ -f "${sm}/data/protectcmds/blockcmds.txt" ]] || cp "${src}/blockcmds.txt" "${sm}/data/protectcmds/"
  if has_item "${PATCHES}" bufferfix; then
    # same memcpy fix is already in the binaries
    sed -i 's/^osfix_enable *= *1/osfix_enable = 0/' "${sm}/data/protectcmds/protectcmds.ini"
  fi
}

# Client status/ping -> SMAC's sm_status/sm_ping (with hidecmds or ProtectCMDS).
want_status_ping() {
  [[ -d "${DIR}/cstrike/addons/sourcemod" ]] \
    && { has_item "${PATCHES}" hidecmds || has_item "${PLUGINS}" protectcmds; }
}

install_status_ping() {
  local sm="${DIR}/cstrike/addons/sourcemod"
  log "status/ping plugin"
  rm -f "${sm}/plugins/protectcmds_status.smx"   # replaced by status_ping.smx
  if "${sm}/scripting/spcomp" "${ROOT}/extras/status_ping/status_ping.sp" -o"${sm}/plugins/status_ping.smx" \
       -i"${sm}/scripting/include" >"${CACHE_DIR}/status_ping-compile.log" 2>&1; then
    echo "    client status/ping -> sm_status/sm_ping (status_ping.smx)"
  else
    warn "status_ping.sp did not compile (log: ${CACHE_DIR}/status_ping-compile.log)"
  fi
}

# Stock basecommands rebuilt from the installed SourceMod's own sources, see extras/basecommands.
# Any failure leaves the stock plugin in place.
BASECOMMANDS_DONE=0
install_basecommands() {
  local sm="${DIR}/cstrike/addons/sourcemod" src="${ROOT}/extras/basecommands"
  [[ -d "${sm}" ]] || { warn "basecommands needs SourceMod; skipped"; return 0; }
  log "basecommands (no sm_execcfg, kick reasons)"
  # oldspcomp (SourcePawn 1, shipped with SM 1.13) rounds like the older compilers
  local comp="${sm}/scripting/oldspcomp"
  [[ -f "${comp}" ]] || comp="${sm}/scripting/spcomp"
  chmod +x "${comp}" 2>/dev/null || true
  local tmp logf="${CACHE_DIR}/basecommands-compile.log"
  tmp="$(mktemp -d)"
  if python3 -I "${src}/patch.py" "${sm}/scripting" "${tmp}/src" >"${logf}" 2>&1 &&
     (cd "${tmp}/src" && "${comp}" basecommands.sp -o"${tmp}/basecommands.smx" -i"${sm}/scripting/include") >>"${logf}" 2>&1 &&
     [[ -s "${tmp}/basecommands.smx" ]]; then
    mkdir -p "${sm}/plugins/disabled"
    # keep the stock build once; a re-run must not overwrite it with the patched one
    [[ -f "${sm}/plugins/basecommands.smx" && ! -f "${sm}/plugins/disabled/basecommands.smx.stock" ]] &&
      cp "${sm}/plugins/basecommands.smx" "${sm}/plugins/disabled/basecommands.smx.stock"
    install -m 644 "${tmp}/basecommands.smx" "${sm}/plugins/basecommands.smx"
    # keep a list the admin already edited
    [[ -f "${sm}/configs/kick_reasons.txt" ]] || cp "${src}/kick_reasons.txt" "${sm}/configs/"
    BASECOMMANDS_DONE=1
    echo "    built with ${comp##*/}"
  else
    warn "patched basecommands not built, stock plugin kept (log: ${logf})"
    cat "${logf}" >&2
  fi
  rm -rf "${tmp}"
}

write_configs() {
  local cfg="${DIR}/cstrike/cfg/server.cfg"
  mkdir -p "${DIR}/cstrike/cfg"
  if [[ ! -f "${cfg}" || ! -f "${DIR}/.installer" ]]; then
    log "server.cfg"
    [[ -f "${cfg}" && ! -f "${cfg}.orig" ]] && cp -f "${cfg}" "${cfg}.orig"
    {
      echo "hostname \"${HOSTNAME_CFG}\""
      [[ -n "${RCON_PASSWORD}" ]] && echo "rcon_password \"${RCON_PASSWORD}\""
      echo "sv_lan 0"
      echo "sv_cheats 0"
      echo "sv_pure 0"
      echo "mp_dynamicpricing 0"
      echo "exec banned_user.cfg"
      echo "exec banned_ip.cfg"
      echo "writeid"
      echo "writeip"
    } >"${cfg}"
  fi

  # A missing or empty ban list makes the engine print "file size larger than 20MB".
  local f
  for f in banned_user.cfg banned_ip.cfg; do
    [[ -s "${DIR}/cstrike/cfg/${f}" ]] || echo "// ${f}" >"${DIR}/cstrike/cfg/${f}"
  done

  cat >"${DIR}/start-server.sh" <<EOF
#!/usr/bin/env bash
# Generated by v34_server_base install.sh
cd "\$(dirname "\$0")"
export LD_LIBRARY_PATH=".:bin:\${LD_LIBRARY_PATH:-}"
exec ./srcds_run -game cstrike -console -port \${PORT:-${PORT}} -tickrate 66 \\
  -maxplayers \${MAXPLAYERS:-32} -insecure -nomaster -localcser -norestart \\
  +map \${MAP:-de_dust2} "\$@"
EOF
  chmod +x "${DIR}/start-server.sh"
}

write_state() {
  cat >"${DIR}/.installer" <<EOF
date=$(date -u +%Y-%m-%dT%H:%M:%SZ)
installer=$(git -C "${ROOT}" rev-parse --short HEAD 2>/dev/null || echo unknown)
server_source=${SERVER_SOURCE}
sm=${SM_SOURCE}
sm_line=${SM_LINE}
metamod=${METAMOD}
patches=${PATCHES}
valve_rc=${VALVE_RC}
plugins=${PLUGINS}
EOF
}

smoke() {
  log "Smoke test"
  # `meta version` must show the package's version and commit
  local meta=() m pkg="${DIR}/cstrike/addons/metamod/css34-package.json"
  if [[ "${SM_SOURCE}" == ours && -f "${pkg}" ]]; then
    while read -r m; do meta+=(--expect-meta "${m}"); done < <(python3 -I -c \
      'import json, sys; m = json.load(open(sys.argv[1])); print("version " + m["mm_product_version"]); print(m["mm_commit"][:7])' "${pkg}")
  fi
  # SourceMod logs every gamedata override it parses.
  local hotfix=() path _
  if [[ "${SM_SOURCE}" == ours ]]; then
    while read -r path _; do
      hotfix+=(--expect-console "Parsed custom gamedata override file: ${path#addons/sourcemod/gamedata/}")
    done < <(manifest_hotfixes "${SM_LINE}")
  fi
  local basecmds=()
  if has_item "${PLUGINS}" basecommands && [[ "${SM_SOURCE}" == ours || "${BASECOMMANDS_DONE}" == 1 ]]; then
    basecmds=(--expect-plugin "no execcfg")
  fi
  python3 -I "${ROOT}/lib/smoke.py" "${DIR}" \
    ${basecmds[@]+"${basecmds[@]}"} \
    --sm "${SM_SOURCE}" ${meta[@]+"${meta[@]}"} ${hotfix[@]+"${hotfix[@]}"} \
    $(has_item "${PLUGINS}" smac && echo --expect-plugin smac) \
    $(has_item "${PLUGINS}" protectcmds && echo --expect-ext ProtectCMDS) \
    $(want_status_ping && echo --expect-plugin status/ping)
}

interactive() {
  local a lines
  ask() { local q="$1" def="$2"; read -r -p "$q [$def]: " a </dev/tty; echo "${a:-$def}"; }
  echo "CS:S v34 base installer"
  DIR="$(ask "Install directory" "${DIR}")"
  SERVER_SOURCE="$(ask "Server files: auto | mirror | rom4s | skip" "${SERVER_SOURCE}")"
  SM_SOURCE="$(ask "SourceMod: ours | rom4s | myarena | none" "${SM_SOURCE}")"
  if [[ "${SM_SOURCE}" == ours ]]; then
    lines="$(manifest_lines | tr '\n' ' ')"
    SM_LINE="$(ask "SourceMod line (${lines% })" "${SM_LINE}")"
    if line_has_legacy_mm "${SM_LINE}"; then
      METAMOD="$(ask "Metamod: default (MM 1.12 + DHooks) | legacy (MM 1.10.7, 1.ep1 core)" "${METAMOD}")"
    fi
  fi
  PATCHES="$(ask "Patches (bufferfix,steamclient,steamdeny,lanfix,hidecmds,logonmsg,staticprop,botbuyzone | all | none)" "${PATCHES}")"
  VALVE_RC="$(ask "valve.rc: auto | stock | debian9 | minimal" "${VALVE_RC}")"
  PLUGINS="$(ask "Plugins (smac,protectcmds,basecommands | none)" "${PLUGINS}")"
  [[ "$(ask "Run smoke test after install? (y/n)" n)" == y ]] && SMOKE=1
  return 0
}

# ---- main -------------------------------------------------------------------
ARGC=$#
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dir) DIR="$2"; shift 2 ;;
    --cache) CACHE_DIR="$2"; shift 2 ;;
    --server-source) SERVER_SOURCE="$2"; shift 2 ;;
    --sm) SM_SOURCE="$2"; shift 2 ;;
    --sm-line) SM_LINE="$2"; shift 2 ;;
    --sm-pinned) SM_PINNED=1; shift ;;
    --metamod) METAMOD="$2"; shift 2 ;;
    --patch|--patches) PATCHES="$2"; shift 2 ;;
    --valve-rc) VALVE_RC="$2"; shift 2 ;;
    --plugins) PLUGINS="$2"; shift 2 ;;
    --smac-mode) SMAC_MODE="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --hostname) HOSTNAME_CFG="$2"; shift 2 ;;
    --rcon) RCON_PASSWORD="$2"; shift 2 ;;
    --deps) INSTALL_DEPS=1; shift ;;
    --deps-only) INSTALL_DEPS=2; shift ;;
    --smoke) SMOKE=1; shift ;;
    --force) FORCE=1; shift ;;
    -y|--yes) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

[[ "${INSTALL_DEPS}" != 0 ]] && install_deps
[[ "${INSTALL_DEPS}" == 2 ]] && exit 0
need python3; need curl; need unzip; need tar
[[ -f "${MANIFEST}" ]] || die "missing ${MANIFEST}"

SM_SOURCE="${SM_SOURCE:-$(manifest_get sourcemod.default)}"
SM_LINE="${SM_LINE:-$(manifest_get sourcemod.ours.default_line)}"
if [[ "${ARGC}" -eq 0 && "${ASSUME_YES}" == 0 && -t 0 ]]; then
  interactive
fi
[[ "${SM_SOURCE}" == ours ]] || SM_LINE=""
case "${METAMOD}" in default|legacy) ;; *) die "unknown --metamod ${METAMOD} (default | legacy)" ;; esac
[[ "${METAMOD}" == default || "${SM_SOURCE}" == ours ]] || die "--metamod legacy needs --sm ours"
if [[ "${METAMOD}" == legacy ]] && ! line_has_legacy_mm "${SM_LINE}"; then
  die "--metamod legacy: line ${SM_LINE} has no legacy Metamod build (only sm11-oldstable has one)"
fi

PATCHES="$(normalize_list "${PATCHES}" "${ALL_PATCHES}")"
PLUGINS="$(normalize_list "${PLUGINS}" "${ALL_PLUGINS}")"
for p in ${PATCHES//,/ }; do [[ " ${ALL_PATCHES} " == *" ${p} "* ]] || die "unknown patch: ${p}"; done
for p in ${PLUGINS//,/ }; do [[ " ${ALL_PLUGINS} " == *" ${p} "* ]] || die "unknown plugin: ${p}"; done
case "${VALVE_RC}" in auto|stock|debian9|minimal) ;; *) die "unknown --valve-rc ${VALVE_RC}" ;; esac
case "${SERVER_SOURCE}" in auto|mirror|rom4s|skip) ;; *) die "unknown --server-source ${SERVER_SOURCE}" ;; esac
case "${SMAC_MODE}" in auto|compile|prebuilt) ;; *) die "unknown --smac-mode ${SMAC_MODE}" ;; esac

mkdir -p "${DIR}"
DIR="$(cd "${DIR}" && pwd)"
CACHE_DIR="${CACHE_DIR:-${DIR}/.cache}"
mkdir -p "${CACHE_DIR}"

log "Install to ${DIR}"
echo "    server=${SERVER_SOURCE} sm=${SM_SOURCE}${SM_LINE:+/${SM_LINE} metamod=${METAMOD}} patches=${PATCHES:-none} valve.rc=${VALVE_RC} plugins=${PLUGINS:-none}"

if [[ "${SERVER_SOURCE}" == skip ]]; then
  [[ -f "${DIR}/cstrike/bin/server_i486.so" ]] || die "--server-source skip: no server in ${DIR}"
else
  install_server
fi
apply_binary_patches
install_valve_rc
install_sourcemod
has_item "${PLUGINS}" smac && install_smac
has_item "${PLUGINS}" protectcmds && install_protectcmds
has_item "${PLUGINS}" basecommands && install_basecommands
want_status_ping && install_status_ping
write_configs
write_state

log "Done: ${DIR}"
echo "    start: ${DIR}/start-server.sh   (PORT, MAXPLAYERS, MAP env vars)"
[[ "${SMOKE}" == 1 ]] && smoke
exit 0
