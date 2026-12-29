#!/usr/bin/env bash
set -euo pipefail

# let's have reproducable tests - pin to specific versions
ARCHITECT_VERSION="8.6.0"
HELM_VERSION="4.0.0"
JQ_VERSION="1.8.1"
LOKITOOL_VERSION="3.7.8"
PINT_VERSION="0.79.0"
PROMETHEUS_VERSION="3.15.0"
YQ_VERSION="4.54.1"
LOGQLLINT_VERSION="0.0.2"

GIT_WORKDIR=$(git rev-parse --show-toplevel)
OS_BASE="$(uname -s)"

case "${OS_BASE}" in
Linux*)
    TAR_CMD="$(command -v tar || true)"

    export ARCHITECT_BIN_FILE="architect-linux-amd64"
    export ARCHITECT_SOURCE="https://github.com/giantswarm/architect/releases/download/v${ARCHITECT_VERSION}/architect-linux-amd64"
    export HELM_SOURCE="https://get.helm.sh/helm-v${HELM_VERSION}-linux-amd64.tar.gz"
    export JQ_BIN_FILE="jq-linux-amd64"
    export JQ_SOURCE="https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-linux-amd64"
    export LOKITOOL_BIN_FILE="lokitool-linux-amd64"
    export LOKITOOL_SOURCE="https://github.com/grafana/loki/releases/download/v${LOKITOOL_VERSION}/lokitool-linux-amd64.zip"
    export PINT_BIN_FILE="pint-linux-amd64"
    export PINT_SOURCE="https://github.com/cloudflare/pint/releases/download/v${PINT_VERSION}/pint-${PINT_VERSION}-linux-amd64.tar.gz"
    export PROMETHEUS_SOURCE="https://github.com/prometheus/prometheus/releases/download/v${PROMETHEUS_VERSION}/prometheus-${PROMETHEUS_VERSION}.linux-amd64.tar.gz"
    export YQ_BIN_FILE="yq_linux_amd64"
    export YQ_SOURCE="https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_amd64.tar.gz"
    export LOGQLLINT_SOURCE="https://github.com/giantswarm/logql-lint/releases/download/v${LOGQLLINT_VERSION}/logql-lint-v${LOGQLLINT_VERSION}-linux-amd64.tar.gz"
    ;;

Darwin*)
    TAR_CMD="$(command -v gtar || true)"

    export ARCHITECT_BIN_FILE="architect-darwin-amd64"
    export ARCHITECT_SOURCE="https://github.com/giantswarm/architect/releases/download/v${ARCHITECT_VERSION}/architect-darwin-amd64"
    export HELM_SOURCE="https://get.helm.sh/helm-v${HELM_VERSION}-darwin-amd64.tar.gz"
    export JQ_BIN_FILE="jq-macos-amd64"
    export JQ_SOURCE="https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-macos-amd64"
    export LOKITOOL_BIN_FILE="lokitool-darwin-amd64"
    export LOKITOOL_SOURCE="https://github.com/grafana/loki/releases/download/v${LOKITOOL_VERSION}/lokitool-darwin-amd64.zip"
    export PINT_BIN_FILE="pint-darwin-amd64"
    export PINT_SOURCE="https://github.com/cloudflare/pint/releases/download/v${PINT_VERSION}/pint-${PINT_VERSION}-darwin-amd64.tar.gz"
    export PROMETHEUS_SOURCE="https://github.com/prometheus/prometheus/releases/download/v${PROMETHEUS_VERSION}/prometheus-${PROMETHEUS_VERSION}.darwin-amd64.tar.gz"
    export YQ_BIN_FILE="yq_darwin_amd64"
    export YQ_SOURCE="https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_darwin_amd64.tar.gz"
    export LOGQLLINT_SOURCE="https://github.com/giantswarm/logql-lint/releases/download/v${LOGQLLINT_VERSION}/logql-lint-v${LOGQLLINT_VERSION}-darwin-amd64.tar.gz"
    ;;

*)
    echo "${OS_BASE} not supported - if needed, please implement by your own."
    exit 1
    ;;

esac

# check_requirements fails at once, naming the missing command or the bad
# setting, instead of letting it show up later as a corrupt download.
check_requirements() {
    local cmd missing=0 sha_cmd

    case "${OS_BASE}" in
    Darwin*) sha_cmd="shasum" ;;
    *)       sha_cmd="sha256sum" ;;
    esac

    if [[ -z "${TAR_CMD:-}" ]]; then
        echo "Required command not found: $([[ "${OS_BASE}" == Darwin* ]] && echo gtar || echo tar) (needed to extract archives)" >&2
        missing=1
    fi
    for cmd in curl unzip od awk "$sha_cmd"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            echo "Required command not found: $cmd" >&2
            missing=1
        fi
    done
    if ((missing)); then
        return 1
    fi

    if [[ ! "${FETCH_TOOLS_MAX_TIME:-900}" =~ ^[0-9]+$ ]]; then
        echo "FETCH_TOOLS_MAX_TIME must be a number of seconds, got '${FETCH_TOOLS_MAX_TIME}'" >&2
        return 1
    fi
}

# sha256_of prints the SHA-256 of a file (sha256sum on Linux, shasum on macOS).
sha256_of() {
    case "${OS_BASE}" in
    Darwin*) shasum -a 256 "$1" | awk '{print $1}' ;;
    *)       sha256sum "$1" | awk '{print $1}' ;;
    esac
}

# is_valid_download succeeds if the file is a complete archive of the type its
# name says (tar.gz or zip) or, for other names, a native executable (ELF on
# Linux, Mach-O on macOS), so an HTML error page with a 200 status is rejected.
is_valid_download() {
    local file="$1" magic

    case "${file##*/}" in
      *.tar*) "$TAR_CMD" --list --gzip --file "$file" >/dev/null 2>&1 ;;
      *.zip)  unzip -tqq "$file" >/dev/null 2>&1 ;;
      *)
        magic="$(od -An -tx1 -N4 "$file" 2>/dev/null | tr -d ' \n')"
        case "${OS_BASE}" in
        Darwin*)
            # Mach-O 32/64 bit, either byte order, or a universal binary
            case "$magic" in
            feedface|feedfacf|cefaedfe|cffaedfe|cafebabe) return 0 ;;
            esac
            ;;
        *)
            [[ "$magic" == "7f454c46" ]] && return 0
            ;;
        esac
        return 1
        ;;
    esac
}

# curl_get fetches a URL into a file. It fails, and sets CURL_ERROR to the
# reason, if curl itself fails (DNS, connect, timeout, stalled or cut transfer)
# or the HTTP status is not 2xx. A stalled transfer (less than 10 KB/s for 30 s)
# is aborted; the overall cap is generous so slow links can still fetch large
# archives. The cap can be overridden with FETCH_TOOLS_MAX_TIME (seconds).
curl_get() {
    local url="$1" dest="$2" rc=0 status

    status="$(curl --silent --show-error --location --fail \
        --connect-timeout 10 --max-time "${FETCH_TOOLS_MAX_TIME:-900}" \
        --speed-limit 10240 --speed-time 30 \
        --write-out '%{http_code}' \
        --output "$dest" "$url")" || rc=$?

    if ((rc != 0)); then
        if [[ "$status" == 000 || -z "$status" ]]; then
            CURL_ERROR="no HTTP response (curl exit $rc)"
        else
            CURL_ERROR="transfer failed with HTTP $status (curl exit $rc)"
        fi
        return 1
    fi
    if [[ "$status" != 2* ]]; then
        CURL_ERROR="HTTP status '$status'"
        return 1
    fi
}

# backoff sleeps before the next attempt: 5, 10, 20, 40 seconds.
backoff() {
    sleep $((5 * (1 << ($1 - 1))))
}

# checksum_entry prints the SHA-256 listed for an asset in a checksum file
# ("<sha256>  <name>" lines), or nothing if the asset is not listed with a
# 64-hex hash. The name may carry a leading '*' (binary mode).
checksum_entry() {
    awk -v n="$2" '($2 == n || $2 == "*" n) && $1 ~ /^[0-9a-fA-F]{64}$/ {print $1; exit}' "$1"
}

# fetch_checksums downloads a checksum file, with its own retries, and checks
# that it lists the asset (an HTML error page or empty body with HTTP 200 does
# not). On failure it sets CHECKSUM_ERROR (checksum URL plus the reason) and fails.
#   fetch_checksums <checksum-url> <destfile> <asset-name>
fetch_checksums() {
    local checksumurl="$1" dest="$2" asset="$3" attempt reason
    local max_attempts=3

    for ((attempt = 1; attempt <= max_attempts; attempt++)); do
        if curl_get "$checksumurl" "$dest"; then
            if [[ -n "$(checksum_entry "$dest" "$asset")" ]]; then
                return 0
            fi
            reason="response does not list $asset with a SHA-256"
        else
            reason="$CURL_ERROR"
        fi
        echo "## Could not fetch checksums $checksumurl: $reason (attempt $attempt/$max_attempts)" >&2
        CHECKSUM_ERROR="could not fetch checksums $checksumurl: $reason"
        rm -f "$dest"
        if ((attempt < max_attempts)); then
            backoff "$attempt"
        fi
    done
    return 1
}

# verify_checksum checks a downloaded file against the entry for its name in an
# already fetched checksum file. It prints the reason to stderr and sets
# CHECKSUM_ERROR on failure; it returns 2 if the asset is not listed (this
# cannot change between attempts) and 1 if the hash differs.
verify_checksum() {
    local file="$1" sumfile="$2" checksumurl="$3" expected actual
    local name="${1##*/}"

    expected="$(checksum_entry "$sumfile" "$name")"
    if [[ -z "$expected" ]]; then
        CHECKSUM_ERROR="asset $name is not listed in $checksumurl"
        echo "## $CHECKSUM_ERROR" >&2
        return 2
    fi

    actual="$(sha256_of "$file")"
    if [[ "$actual" != "$expected" ]]; then
        CHECKSUM_ERROR="checksum mismatch for $name: expected $expected (from $checksumurl), got $actual"
        echo "## $CHECKSUM_ERROR" >&2
        return 1
    fi
    echo "## Checksum OK for $name ($actual)"
}

# download fetches a file, retrying on curl and HTTP errors, on responses that
# are not the expected archive or binary (GitHub sometimes answers with an error
# page or an empty body) and on checksum mismatches. The checksum file is
# fetched once, before the archive, so its failure does not re-download the
# archive. It fails with a message naming the tool, the URL and the last problem.
#   download <tool> <url> <destfile> [<checksum-file-url>]
download() {
    local tool="$1" && shift
    local sourceurl="$1" && shift
    local destfile="$1" && shift
    local checksumurl="${1:-}"

    local max_attempts=5
    local attempt ok vrc last_error="" sumfile=""
    CURL_ERROR=""
    CHECKSUM_ERROR=""

    # download files only if they don't exist yet
    if [[ ! -f "$destfile" ]]; then
        if [[ -n "$checksumurl" ]]; then
            sumfile="${destfile}.checksums"
            if ! fetch_checksums "$checksumurl" "$sumfile" "${destfile##*/}"; then
                echo "## Failed downloading $tool from $sourceurl: $CHECKSUM_ERROR" >&2
                return 1
            fi
        fi

        for ((attempt = 1; attempt <= max_attempts; attempt++)); do
            echo "## Downloading $tool from $sourceurl (attempt $attempt/$max_attempts)"
            rm -f "$destfile"
            ok=0

            if ! curl_get "$sourceurl" "$destfile"; then
                last_error="$CURL_ERROR"
                echo "## Failed fetching $sourceurl: $last_error" >&2
            elif ! is_valid_download "$destfile"; then
                last_error="${destfile##*/} is not a valid archive or executable"
                echo "## Got $sourceurl, but ${destfile##*/} is not a valid archive or executable" >&2
            else
                vrc=0
                if [[ -n "$sumfile" ]]; then
                    verify_checksum "$destfile" "$sumfile" "$checksumurl" || vrc=$?
                fi
                if ((vrc == 0)); then
                    ok=1
                else
                    last_error="$CHECKSUM_ERROR"
                    # an unlisted asset cannot change between attempts
                    if ((vrc == 2)); then
                        rm -f "$destfile"
                        break
                    fi
                fi
            fi

            if ((ok)); then
                break
            fi

            rm -f "$destfile"
            if ((attempt < max_attempts)); then
                backoff "$attempt"
            fi
        done
        if [[ -n "$sumfile" ]]; then rm -f "$sumfile"; fi
        if ((attempt > max_attempts)); then attempt=$max_attempts; fi

        if [[ ! -f "$destfile" ]]; then
            echo "## Failed downloading $tool from $sourceurl after $attempt attempt(s) (last error: ${last_error:-unknown})" >&2
            return 1
        fi
    fi
}

extract() {
    local binfile="$1" && shift
    local sourceurl="$1" && shift
    local archivebinpath="$1" && shift
    local stripcomponents="${1:-1}"
    local checksumurl="${2:-}"

    local archivefile
    remotearchivefile="${sourceurl##*/}"
    archivefile="${TMP_DIR}/${remotearchivefile}"

    # extract files only if not exist yet
    if [[ ! -f "$binfile" ]]; then
        echo
        echo "## Installing $binfile"

        download "${binfile##*/}" "$sourceurl" "$archivefile" "$checksumurl"
        archivedir="$TMP_DIR/${remotearchivefile}.extracted"
        mkdir -p "$archivedir"

        case "$archivefile" in
          *.tar*)
            echo "## Contents for $archivefile:"
            "$TAR_CMD" --list --gzip --verbose --file "$archivefile"

            echo "## Extracted files:"
            "$TAR_CMD" --extract --gzip --verbose --file "$archivefile" \
                --directory "$archivedir" \
                --strip-components "$stripcomponents"
            ;;
          *.zip)
            echo "## Contents for $archivefile:"
            unzip -l "$archivefile"

            echo "## Extracted files:"
            unzip -q "$archivefile" -d "$archivedir" "$archivebinpath"
            ;;
          *)
            # assuming it's a binary
            mv "$archivefile" "$archivedir/$archivebinpath"
            ;;
        esac

        mv "$archivedir/$archivebinpath" "$binfile"
        chmod +x "$binfile"
    fi

    if [[ ! -f "$binfile" ]]; then
        echo "Failed downloading $binfile"
        return 1
    fi
}

main() {
    check_requirements

    TMP_DIR="$(mktemp -d -t fetch-tools-XXXXXXXXXX)"
    trap 'rm -rf "$TMP_DIR"' EXIT

    extract \
        "${GIT_WORKDIR}/test/hack/bin/architect" \
        "$ARCHITECT_SOURCE" \
        "$ARCHITECT_BIN_FILE"

    extract \
        "${GIT_WORKDIR}/test/hack/bin/helm" \
        "$HELM_SOURCE" \
        "helm" \
        1 \
        "${HELM_SOURCE}.sha256sum"

    extract \
        "${GIT_WORKDIR}/test/hack/bin/jq" \
        "$JQ_SOURCE" \
        "$JQ_BIN_FILE" \
        1 \
        "${JQ_SOURCE%/*}/sha256sum.txt"

    extract \
        "${GIT_WORKDIR}/test/hack/bin/lokitool" \
        "$LOKITOOL_SOURCE" \
        "$LOKITOOL_BIN_FILE" \
        1 \
        "${LOKITOOL_SOURCE%/*}/SHA256SUMS"

    extract \
        "${GIT_WORKDIR}/test/hack/bin/pint" \
        "$PINT_SOURCE" \
        "$PINT_BIN_FILE" \
        0 \
        "${PINT_SOURCE%/*}/checksums.txt"

    extract \
        "${GIT_WORKDIR}/test/hack/bin/promtool" \
        "$PROMETHEUS_SOURCE" \
        "promtool" \
        1 \
        "${PROMETHEUS_SOURCE%/*}/sha256sums.txt"

    extract \
        "${GIT_WORKDIR}/test/hack/bin/yq" \
        "$YQ_SOURCE" \
        "$YQ_BIN_FILE"

    extract \
        "${GIT_WORKDIR}/test/hack/bin/logql-lint" \
        "$LOGQLLINT_SOURCE" \
        "logql-lint"
}

main "$@"
