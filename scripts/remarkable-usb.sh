#!/bin/bash
# remarkable-usb - inspect a reMarkable tablet over USB SSH, pick a planner
# document, and back it up to this Mac.
#
# This script never changes system networking. It only reads: `status` reports
# what the routing table looks like, and `identify`/`backup` read from the
# device over SSH. If the tablet is unreachable, disconnect the VPN (or run
# offline) before using it; no route is added or removed here.
#
# Usage:
#   ./remarkable-usb.sh status     # show USB interface, routes and reachability
#   ./remarkable-usb.sh identify   # read-only: pick a planner document (fzf)
#   ./remarkable-usb.sh backup ID  # copy a document bundle to this Mac
#   ./remarkable-usb.sh pdfswap ID PDF [--yes]  # replace a document's PDF (same page count)
#   ./remarkable-usb.sh sync PDF [--yes]   # pick, back up, replace in one pass
#   ./remarkable-usb.sh ssh        # open a shell on the tablet
#
# Debug: every step traces to stderr. Disable with DEBUG=0, or send trace to a
# file with DEBUG_LOG=/tmp/remarkable.log.
#
set -uo pipefail

DEVICE_IP="10.11.99.1"      # reMarkable address on its USB link
LOCAL_PREFIX="10.11.99."    # subnet shared with the USB link
IFACE="en7"                 # override with IFACE=... if the tablet enumerates elsewhere
SSH_PORT=22
XOCHITL="/home/root/.local/share/remarkable/xochitl"
SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)

# Set by identify() so a caller can reuse the chosen document.
PICKED_ID=""
PICKED_NAME=""
PICKED_PAGES=""

DEBUG="${DEBUG:-1}"
DEBUG_LOG="${DEBUG_LOG:-}"
START_TS=$(date +%s)

# dbg <message...> - timestamped trace line on stderr (and optional log file).
dbg() {
	[[ "${DEBUG}" == "1" ]] || return 0
	local line
	line=$(printf '[%s +%ss] %s' "$(date +%H:%M:%S)" "$(( $(date +%s) - START_TS ))" "$*")
	printf '%s\n' "${line}" >&2
	[[ -n "${DEBUG_LOG}" ]] && printf '%s\n' "${line}" >>"${DEBUG_LOG}"
	return 0
}

# dbg_kv <label> <value> - trace a name/value pair, flagging empty values.
dbg_kv() {
	if [[ -z "${2:-}" ]]; then
		dbg "  ${1} = <empty>"
	else
		dbg "  ${1} = ${2}"
	fi
}

# run_dbg <command...> - trace a command, its output and its exit code.
run_dbg() {
	dbg "RUN: $*"
	local out rc
	out=$("$@" 2>&1)
	rc=$?
	if [[ -n "${out}" ]]; then
		while IFS= read -r one; do dbg "  out| ${one}"; done <<<"${out}"
	fi
	dbg "EXIT: ${rc} <- $*"
	return ${rc}
}

# Locate the USB interface by its 10.11.99.x address rather than trusting a name.
detect_iface() {
	local found candidates
	dbg "detect_iface: scanning interfaces for 'inet ${LOCAL_PREFIX}x'"
	candidates=$(ifconfig 2>/dev/null | awk -v pre="inet ${LOCAL_PREFIX}" '
		/^[a-z0-9]+:/ { iface = $1; sub(/:$/, "", iface) }
		$0 ~ pre { print iface }
	')
	dbg_kv "candidate count" "$(printf '%s' "${candidates}" | grep -c . || true)"
	if [[ -n "${candidates}" ]]; then
		while IFS= read -r c; do dbg "  candidate: ${c}"; done <<<"${candidates}"
	fi
	found=$(printf '%s\n' "${candidates}" | head -1)
	if [[ -n "${found}" ]]; then
		IFACE="${found}"
		dbg "detect_iface: using IFACE=${IFACE}"
		return 0
	fi
	dbg "detect_iface: no interface matched ${LOCAL_PREFIX}x"
	return 1
}

# Is the device port open? Uses nc with a short timeout.
port_open() {
	local rc
	dbg "port_open: probing ${DEVICE_IP}:${SSH_PORT} (nc -z -G 2)"
	nc -z -G 2 "${DEVICE_IP}" "${SSH_PORT}" >/dev/null 2>&1
	rc=$?
	dbg "port_open: nc exit=${rc} -> $([[ ${rc} -eq 0 ]] && echo REACHABLE || echo UNREACHABLE)"
	[[ ${rc} -eq 0 ]]
}

# Dump the bits of ifconfig that matter for this interface.
dump_iface() {
	local name="${1:-${IFACE}}"
	dbg "dump_iface: ${name}"
	if ifconfig "${name}" >/dev/null 2>&1; then
		local inet status
		inet=$(ifconfig "${name}" | awk '/inet /{print $2; exit}')
		status=$(ifconfig "${name}" | awk '/status:/{print $2; exit}')
		dbg_kv "  inet" "${inet}"
		dbg_kv "  status" "${status}"
	else
		dbg "  interface ${name} does not exist"
	fi
}

# Dump every route touching the tablet subnet, with the owning interface.
dump_routes() {
	dbg "dump_routes: netstat entries matching ${LOCAL_PREFIX}"
	local lines count
	lines=$(netstat -rn -f inet 2>/dev/null | awk -v pre="${LOCAL_PREFIX}" '$1 ~ "^"pre')
	count=$(printf '%s' "${lines}" | grep -c . || true)
	dbg_kv "  matching routes" "${count}"
	if [[ -n "${lines}" ]]; then
		while IFS= read -r r; do dbg "  route| ${r}"; done <<<"${lines}"
	fi
}

# Which interface would the kernel pick for the device address right now?
dump_lookup() {
	dbg "dump_lookup: route -n get ${DEVICE_IP}"
	local pick
	pick=$(route -n get "${DEVICE_IP}" 2>/dev/null | awk '/interface:/{print $2; exit}')
	dbg_kv "  kernel picks" "${pick}"
	if [[ -n "${pick}" && "${pick}" == utun* ]]; then
		dbg "  VERDICT: VPN (${pick}) is capturing the device address"
	elif [[ -n "${pick}" ]]; then
		dbg "  VERDICT: routed via ${pick} (expected for the USB link)"
	else
		dbg "  VERDICT: no route resolved"
	fi
}

show_status() {
	dbg "=== status: begin (pid=$$, user=${USER:-?}) ==="
	dbg_kv "DEVICE_IP" "${DEVICE_IP}"
	dbg_kv "LOCAL_PREFIX" "${LOCAL_PREFIX}"
	dbg_kv "IFACE (initial)" "${IFACE}"

	echo "== USB interface =="
	if detect_iface; then
		echo "  found ${IFACE} with ${LOCAL_PREFIX}x address"
		ifconfig "${IFACE}" | awk '/inet /{print "  " $2}'
		dump_iface
	else
		echo "  NOT FOUND - is the tablet connected by USB and unlocked?"
	fi

	echo "== routes for ${LOCAL_PREFIX}0/29 =="
	local routes
	routes=$(netstat -rn -f inet 2>/dev/null | awk -v pre="${LOCAL_PREFIX}" '$1 ~ "^"pre')
	if [[ -z "${routes}" ]]; then
		echo "  (none)"
	else
		echo "${routes}" | sed 's/^/  /'
	fi
	dump_routes
	dump_lookup

	echo "== reachability =="
	if port_open; then
		echo "  ${DEVICE_IP}:22 OPEN"
		dbg "=== status: reachable, done ==="
	else
		echo "  ${DEVICE_IP}:22 unreachable"
		if netstat -rn -f inet 2>/dev/null | grep -q "^${LOCAL_PREFIX}0/29.*utun"; then
			echo "  -> a VPN owns ${LOCAL_PREFIX}0/29; disconnect it to reach the tablet"
			dbg "  hint: VPN route detected for ${LOCAL_PREFIX}0/29"
		fi
		dbg "=== status: unreachable, done ==="
	fi
}

# The tablet runs BusyBox with no python3 and no jq, so it must NOT parse JSON.
# We only tar the small sidecar files to the Mac and parse everything here with
# jq. Ink (.rm) files are excluded so listing stays small and fast.

# Parse one document's sidecar files into a tab-separated manifest row.
# Prints: id, pages, modified, opened, deleted, parent, name
# Returns non-zero (and prints nothing) for folders and trashed documents.
manifest_row() {
	local dir="$1" id="$2"
	local meta="${dir}/${id}.metadata" content="${dir}/${id}.content"
	[[ -f "${meta}" ]] || return 1

	local type deleted parent name mod opened pages
	# jq copes with pretty-printed JSON, escaped quotes and commas in values,
	# none of which could be parsed reliably on the device.
	type=$(jq -r '(.type // "")' "${meta}" 2>/dev/null)
	[[ "${type}" == "DocumentType" ]] || return 1

	deleted=$(jq -r '(.deleted // false)' "${meta}" 2>/dev/null)
	parent=$(jq -r '(.parent // "")' "${meta}" 2>/dev/null)
	# Never look into trash: the metadata flag or reparenting under the virtual
	# "trash" folder, whichever the tablet chose (it sometimes does both).
	[[ "${deleted}" == "true" || "${parent}" == "trash" ]] && return 1

	name=$(jq -r '(.visibleName // "")' "${meta}" 2>/dev/null)
	mod=$(jq -r '(.lastModified // "0")' "${meta}" 2>/dev/null)
	opened=$(jq -r '(.lastOpened // "0")' "${meta}" 2>/dev/null)
	# pageCount is authoritative when present. Otherwise fall back to whichever
	# page-list shape this firmware uses: modern cPages.pages, or the legacy
	# top-level pages array (see rm-send Wire.fs ContentFile).
	pages=$(jq -r '
		.number_of_pages
		// .pageCount
		// (if (.cPages.pages | type) == "array" then (.cPages.pages | length)
		    elif (.pages | type) == "array" then (.pages | length)
		    else 0 end)' "${content}" 2>/dev/null)
	[[ "${pages}" =~ ^[0-9]+$ ]] || pages=0
	[[ "${mod}" =~ ^[0-9]+$ ]] || mod=0
	[[ "${opened}" =~ ^[0-9]+$ ]] || opened=0

	# `read` with IFS collapses adjacent tabs, shifting later fields left. Keep
	# every field non-empty by standing in for a blank parent/name.
	[[ -n "${parent}" ]] || parent="-"
	[[ -n "${name}" ]] || name="(untitled)"

	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"${id}" "${pages}" "${mod}" "${opened}" "${deleted}" "${parent}" "${name}"
}

# Copy only the *.metadata (and *.content for page counts) files to this Mac.
# Nothing else is transferred: no ink (.rm), no thumbnails, no page images.
fetch_sidecars() {
	local dest="$1"
	mkdir -p "${dest}" || return 1
	dbg "fetch_sidecars: fetching *.metadata + *.content from device -> ${dest}"

	# Build an explicit file list on the device and tar only those names. Passing
	# file names avoids relying on --exclude, which BusyBox tar handles unevenly.
	local list=""
	list=$(ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
		"cd ${XOCHITL} && ls -1 *.metadata *.content 2>/dev/null") || list=""
	local wanted
	wanted=$(printf '%s\n' "${list}" | grep -c . || true)
	dbg "fetch_sidecars: device listed ${wanted} sidecar file(s)"
	[[ ${wanted} -gt 0 ]] || return 1

	printf '%s\n' "${list}" | ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
		"cd ${XOCHITL} && tar -cf - -T - 2>/dev/null" \
		| tar -xf - -C "${dest}" 2>/dev/null || return 1

	local n
	n=$(ls -1 "${dest}"/*.metadata 2>/dev/null | wc -l | tr -d ' ')
	dbg "fetch_sidecars: ${n} metadata file(s) received"
	[[ ${n} -gt 0 ]]
}

# Convert epoch milliseconds to a local timestamp (empty when unset).
epoch_ms_to_local() {
	local ms="${1:-0}"
	[[ "${ms}" =~ ^[0-9]+$ ]] || { echo never; return 0; }
	(( ms > 0 )) || { echo never; return 0; }
	date -r $(( ms / 1000 )) '+%Y-%m-%d %H:%M' 2>/dev/null || echo never
}

# Read-only interactive picker. fzf runs locally; the device is queried once.
identify() {
	dbg "=== identify: begin ==="
	command -v fzf >/dev/null 2>&1 || { echo "error: fzf not installed" >&2; return 1; }

	if ! port_open; then
		dbg "identify: device unreachable"
		echo "error: ${DEVICE_IP}:22 unreachable; check the USB cable and disconnect any VPN" >&2
		return 1
	fi

	# One ssh round trip copies sidecars; all JSON parsing happens on this Mac.
	dbg "identify: fetching sidecars (read-only)"
	local workdir
	workdir="${TMPDIR:-/tmp}/rm-identify-$$"
	if ! fetch_sidecars "${workdir}"; then
		dbg "identify: sidecar fetch failed"
		echo "error: could not copy document metadata from the device" >&2
		rm -rf "${workdir}"
		return 1
	fi

	# Build one row per live document. Everything here comes from the sidecars
	# already on disk, so no extra ssh round trip is needed.
	local rows=""
	local meta id pages mod opened deleted parent name
	for meta in "${workdir}"/*.metadata; do
		[[ -f "${meta}" ]] || continue
		id=$(basename "${meta}" .metadata)
		local row
		row=$(manifest_row "${workdir}" "${id}") || continue
		[[ -n "${row}" ]] || continue
		IFS=$'\t' read -r id pages mod opened deleted parent name <<<"${row}"
		# Rank 0 for titles mentioning "planner", so planner documents surface
		# first without hiding everything else.
		local namerank
		namerank=$(printf '%s' "${name}" | tr '[:upper:]' '[:lower:]' | grep -q planner && echo 0 || echo 1)
		rows+="${namerank}"$'\t'"${id}"$'\t'"${pages}"$'\t'"${mod}"$'\t'"${opened}"$'\t'"${name}"$'\n'
	done

	local count
	count=$(printf '%s' "${rows}" | grep -c . || true)
	dbg "identify: non-trashed candidates=${count}"
	if [[ ${count} -eq 0 ]]; then
		echo "No non-trashed documents found on the device." >&2
		rm -rf "${workdir}"
		return 1
	fi

	# Order: "planner" titles first, then most recently modified.
	local sorted
	sorted=$(printf '%s' "${rows}" | sort -t$'\t' -k1,1n -k4,4nr)

	# Preview helper: re-renders the focused row from this same local blob.
	local preview_script="${TMPDIR:-/tmp}/rm-preview-$$.sh"
	local data_file="${TMPDIR:-/tmp}/rm-rows-$$.tsv"
	printf '%s\n' "${sorted}" >"${data_file}"

	# Generate the preview renderer with a heredoc: the row layout is fixed here,
	# so keep this in sync if the manifest columns change.
	cat >"${preview_script}" <<PREVIEW
#!/bin/bash
row=\$(sed -n "\${1}p" "${data_file}")
IFS=\$'\\t' read -r namerank id pages mod opened name <<<"\$row"
fmt() { [ "\${1:-0}" -gt 0 ] 2>/dev/null && date -r \$(( \$1 / 1000 )) '+%Y-%m-%d %H:%M' 2>/dev/null || echo never; }
echo "id:       \$id"
echo "name:     \$name"
echo "modified: \$(fmt \$mod)"
echo "opened:   \$(fmt \$opened)"
echo "pages:    \$pages"
[ "\$namerank" = "0" ] && echo "title:    mentions planner"
PREVIEW
	chmod +x "${preview_script}"
	cleanup_preview() { rm -f "${preview_script}" "${data_file}"; rm -rf "${workdir}"; }
	trap cleanup_preview RETURN

	local header
	header=$'NAME\tPAGES\tMODIFIED(ms)\tOPENED(ms)'

	local pick
	pick=$(printf '%s\n' "${sorted}" | fzf \
		--delimiter='\t' \
		--with-nth=6,3,4,5 \
		--header="${header}" \
		--header-first \
		--prompt='planner> ' \
		--height=80% \
		--reverse \
		--preview="${preview_script} {n}" \
		--preview-window='right:45%:wrap' \
		--preview-label='document detail' \
		--bind='ctrl-/:toggle-preview' \
		--no-multi)

	if [[ -z "${pick}" ]]; then
		dbg "identify: cancelled by user"
		echo "cancelled." >&2
		return 1
	fi

	local namerank chosen_id pages mod opened chosen_name
	IFS=$'\t' read -r namerank chosen_id pages mod opened chosen_name <<<"${pick}"

	dbg "identify: selected id=${chosen_id} name=${chosen_name} pages=${pages}"
	echo
	echo "selected: ${chosen_name}"
	echo "  id:       ${chosen_id}"
	echo "  pages:    ${pages}"
	echo "  modified: $(epoch_ms_to_local "${mod}")"
	PICKED_ID="${chosen_id}"
	PICKED_NAME="${chosen_name}"
	PICKED_PAGES="${pages}"
	echo "PLANNER_ID=${chosen_id} PLANNER_NAME=${chosen_name}"
	return 0
}

# Copy a document bundle from the tablet to this Mac (read-only on the device).
backup() {
	local id="${1:-}"
	if [[ -z "${id}" ]]; then
		echo "usage: $0 backup <document-id>   (ids come from '$0 identify')" >&2
		return 2
	fi
	if ! port_open; then
		echo "error: ${DEVICE_IP}:22 unreachable; check the USB cable and disconnect any VPN" >&2
		return 1
	fi

	local dest="${BACKUP_DIR:-${HOME}/remarkable-backups}"
	local stamp
	stamp=$(date '+%Y%m%d-%H%M%S')
	local target="${dest}/${id}-${stamp}"
	mkdir -p "${target}" || { echo "error: cannot create ${target}" >&2; return 1; }

	dbg "=== backup: id=${id} dest=${target} ==="
	echo "backing up ${id} -> ${target}"

	# Pull the document bundle: metadata, content, page ids and the .rm ink files.
	if ! ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
		"cd ${XOCHITL} && tar -cf - ${id}.metadata ${id}.content ${id} ${id}.thumbnails 2>/dev/null" \
		| tar -xf - -C "${target}" 2>/dev/null; then
		echo "error: transfer failed" >&2
		return 1
	fi

	local nrm files
	nrm=$(find "${target}" -name '*.rm' 2>/dev/null | wc -l | tr -d ' ')
	files=$(find "${target}" -type f 2>/dev/null | wc -l | tr -d ' ')
	dbg "backup: files=${files} rm=${nrm}"
	echo "done: ${files} file(s), ${nrm} ink page(s)"
	echo "backup path: ${target}"

	# A checksum manifest makes later integrity checks possible. Exclude itself.
	( cd "${target}" && find . -type f ! -name SHA256SUMS -exec shasum {} + >SHA256SUMS 2>/dev/null )
	echo "checksums: ${target}/SHA256SUMS"
}

# Replace the background PDF of a document, leaving the ink (.rm) files alone.
#
# What it does, in order:
#   1. finds the PDF currently inside the document folder
#   2. downloads it and compares its page count with the replacement
#   3. refuses if the counts differ: page uuids anchor the ink, so a different
#      count would shift every page after the first difference
#   4. reports how many ink pages will be carried over (information, not a veto)
#   5. backs the document up to this Mac
#   6. overwrites the PDF in place, keeping its filename so the page list in
#      <id>.content stays valid and is never rewritten
#
# It writes nothing unless --yes is passed.
pdfswap() {
	local id="" pdf="" assume_yes=0
	while (($#)); do
		case "$1" in
			--yes|-y) assume_yes=1 ;;
			*) if [[ -z "${id}" ]]; then id="$1"; elif [[ -z "${pdf}" ]]; then pdf="$1"; fi ;;
		esac
		shift
	done

	if [[ -z "${id}" || -z "${pdf}" ]]; then
		echo "usage: $0 pdfswap <document-id> <new.pdf> [--yes]" >&2
		echo "  refuses unless the old and new PDFs have the same page count" >&2
		return 2
	fi
	[[ -f "${pdf}" ]] || { echo "error: no such file: ${pdf}" >&2; return 1; }

	if ! port_open; then
		echo "error: ${DEVICE_IP}:22 unreachable; check the USB cable and disconnect any VPN" >&2
		return 1
	fi

	dbg "=== pdfswap: id=${id} pdf=${pdf} ==="

	# Count the pages of a PDF. The page-tree /Count is authoritative; fall back
	# to counting page objects inside decompressed streams, because browser
	# exports compress those streams and a plain grep would miss them.
	pages_of_pdf() {
		# Use a real PDF parser when one is importable: a PDF may nest page-tree
		# nodes, so /Pages /Count on the first match is a subtotal, not the total
		# (a 62-page planner reports 8 on one inner node). Fall back to counting
		# leaf /Page objects, including those inside compressed object streams.
		python3 - "$1" <<'PYEOF' 2>/dev/null || echo 0
import re, sys, zlib
def from_pypdf(path):
    try:
        from pypdf import PdfReader
        return len(PdfReader(path).pages)
    except Exception:
        return None
PAGE_OBJ = re.compile(rb'/Type\s*/Page[^s]')
def from_structure(path):
    data = open(path, 'rb').read()
    n = len(PAGE_OBJ.findall(data))
    if n == 0:
        for m in re.finditer(rb'stream\r?\n(.*?)\r?\nendstream', data, re.S):
            try: blob = zlib.decompress(m.group(1))
            except Exception: continue
            n += len(PAGE_OBJ.findall(blob))
    return n
n = from_pypdf(sys.argv[1])
print(n if n is not None else from_structure(sys.argv[1]))
PYEOF
	}

	# The PDF sits beside the document folder as <id>.pdf, next to <id>.metadata
	# and <id>.content; the folder <id>/ holds only the per-page ink files.
	# Its page count is the old count: that is what the ink corresponds to.
	dbg "pdfswap: looking for ${XOCHITL}/${id}.pdf and any *.pdf in ${id}/"
	local listing
	# A non-matching glob makes ls exit non-zero even when another path matched,
	# so probe each candidate explicitly. <id>.pdf beside the folder is the
	# normal layout; the in-folder form is kept as a fallback.
	local old_pdf_path=""
	local cand
	for cand in "${XOCHITL}/${id}.pdf" "${XOCHITL}/${id}/${id}.pdf"; do
		local hit
		hit=$(ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
			"test -f '${cand}' && echo '${cand}'" 2>/dev/null) || hit=""
		if [[ -n "${hit}" ]]; then old_pdf_path="${hit}"; break; fi
	done
	local old_pdf
	old_pdf=$(basename "${old_pdf_path:-}")

	if [[ -z "${old_pdf}" ]]; then
		local folder
		folder=$(ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
			"ls -1 ${XOCHITL}/${id} 2>/dev/null" 2>/dev/null) || folder=""
		echo "error: no PDF found for ${id}" >&2
		echo "  expected ${XOCHITL}/${id}.pdf" >&2
		echo "  contents of ${id}/ :" >&2
		printf '%s\n' "${folder}" | head -10 | sed 's/^/    /' >&2
		return 1
	fi
	dbg "pdfswap: existing pdf = ${old_pdf_path}"

	local work="${TMPDIR:-/tmp}/rm-pdfswap-$$"
	mkdir -p "${work}"
	dbg "pdfswap: downloading current PDF for comparison"
	if ! ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
		"cat '${old_pdf_path}'" 2>/dev/null >"${work}/${old_pdf}"; then
		echo "error: could not download the current PDF" >&2
		rm -rf "${work}"
		return 1
	fi

	local old_pages new_pages
	old_pages=$(pages_of_pdf "${work}/${old_pdf}")
	new_pages=$(pages_of_pdf "${pdf}")
	dbg "pdfswap: old.pdf=${old_pdf} old.pages=${old_pages} new.pages=${new_pages}"

	echo "current PDF:  ${old_pdf} (${old_pages} pages)"
	echo "replacement:  $(basename "${pdf}") (${new_pages} pages)"

	# The one gate that matters: page counts must match, or every page after the
	# first difference shifts and existing ink no longer lines up.
	if [[ "${old_pages}" != "${new_pages}" ]]; then
		echo
		echo "REFUSING: page counts differ (${old_pages} -> ${new_pages})." >&2
		echo "Ink is anchored per page; a different count would misalign it." >&2
		rm -rf "${work}"
		return 1
	fi

	# Report ink as information, not as a veto: with matching page counts the
	# ink stays attached to its page those UUIDs are untouched by a PDF swap.
	local ink
	ink=$(printf '%s\n' "${listing}" | grep -c '\.rm$' || true)
	[[ "${ink}" =~ ^[0-9]+$ ]] || ink=0
	echo "ink pages:    ${ink} (preserved: page uuids are not touched)"

	if (( assume_yes == 0 )); then
		echo
		echo "Dry run: nothing written. Re-run with --yes to replace the PDF."
		rm -rf "${work}"
		return 0
	fi

	echo "backing up before modification..."
	backup "${id}" || { echo "error: backup failed, aborting" >&2; rm -rf "${work}"; return 1; }

	# Overwrite the PDF in place at its existing path, so the reference held by
	# <id>.content stays valid and no sidecar is rewritten.
	dbg "pdfswap: uploading over ${old_pdf}"
	if ! ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
		"cat > '${old_pdf_path}'" <"${pdf}"; then
		echo "error: upload failed" >&2
		rm -rf "${work}"
		return 1
	fi

	# Verify what landed is the same size we sent.
	local sent_size got_size
	sent_size=$(wc -c <"${pdf}" | tr -d ' ')
	got_size=$(ssh "${SSH_OPTS[@]}" "root@${DEVICE_IP}" \
		"wc -c < '${old_pdf_path}'" 2>/dev/null | tr -d ' ')
	dbg "pdfswap: sent=${sent_size} landed=${got_size}"
	if [[ "${sent_size}" != "${got_size}" ]]; then
		echo "warning: size mismatch after upload (sent ${sent_size}, got ${got_size})" >&2
	fi

	rm -rf "${work}"
	echo "done: replaced ${old_pdf}. Restart the tablet if the change is not picked up."
}

# One pass: choose a document, back it up, then replace its PDF.
# Waits for confirmation unless --yes is given, so the default is safe.
sync() {
	local pdf="" assume_yes=0
	while (($#)); do
		case "$1" in
			--yes|-y) assume_yes=1 ;;
			*) pdf="$1" ;;
		esac
		shift
	done

	if [[ -z "${pdf}" ]]; then
		echo "usage: $0 sync <new.pdf> [--yes]" >&2
		echo "  pick a document, back it up, replace its PDF in one pass" >&2
		return 2
	fi
	[[ -f "${pdf}" ]] || { echo "error: no such file: ${pdf}" >&2; return 1; }

	dbg "=== sync: pdf=${pdf} yes=${assume_yes} ==="

	# Check reachability once here, so a VPN or unplugged cable reports its own
	# cause instead of surfacing later as "no document selected".
	if ! port_open; then
		echo "error: ${DEVICE_IP}:22 unreachable; check the USB cable and disconnect any VPN" >&2
		return 1
	fi

	# 1. Pick the document (interactive, local fzf).
	echo "== 1/3 choose document =="
	if ! identify; then
		echo "error: no document selected (see above)" >&2
		return 1
	fi
	if [[ -z "${PICKED_ID}" ]]; then
		echo "error: no document selected" >&2
		return 1
	fi
	local id="${PICKED_ID}"
	echo

	# 2. Back it up. This is the undo path, so a failure stops everything.
	echo "== 2/3 back up ${id} =="
	backup "${id}" || { echo "error: backup failed, aborting before any write" >&2; return 1; }
	echo

	# 3. Compare page counts, then replace the PDF.
	echo "== 3/3 replace PDF =="
	# pdfswap re-checks the page counts itself; pass --yes only when asked, so an
	# interactive run still gets a final confirmation.
	if (( assume_yes )); then
		pdfswap "${id}" "${pdf}" --yes
	else
		echo "inspecting before writing..."
		pdfswap "${id}" "${pdf}" || return 1
		echo
		read -r -p "replace the PDF now? [y/N] " reply
		case "${reply}" in
			y|Y|yes|YES) pdfswap "${id}" "${pdf}" --yes ;;
			*) echo "cancelled; nothing written." ;;
		esac
	fi
}

do_ssh() {
	dbg "=== ssh: begin (args: $*) ==="
	if ! port_open; then
		dbg "ssh: aborting, device unreachable"
		echo "error: ${DEVICE_IP}:22 unreachable; check the USB cable and disconnect any VPN" >&2
		return 1
	fi
	# Password lives on the tablet: Settings > Help > About > Copyrights and licenses.
	dbg "ssh: exec ssh root@${DEVICE_IP}"
	exec ssh -o StrictHostKeyChecking=accept-new "root@${DEVICE_IP}" "$@"
}

dbg "invoked as: $0 $*"
dbg "DEBUG=${DEBUG} DEBUG_LOG=${DEBUG_LOG:-<none>}"

case "${1:-status}" in
	status)  show_status ;;
	identify) identify ;;
	backup)   shift; backup "$@" ;;
	pdfswap)  shift; pdfswap "$@" ;;
	sync)     shift; sync "$@" ;;
	ssh)     shift; do_ssh "$@" ;;
	*)
		echo "usage: $0 {status|identify|backup|pdfswap|sync|ssh}" >&2
		exit 2
		;;
esac

dbg "finished with exit code $?"
