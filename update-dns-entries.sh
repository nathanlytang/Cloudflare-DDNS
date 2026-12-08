#!/bin/bash
#
# update-dns-entries.sh - Interactively choose which Cloudflare A records are
# kept up to date by cloudflare-ddns.sh / cloudflare-multi-ddns.sh.
#
# Fetches every A record in the given zone(s), marks the ones already listed in
# the dns-entries file, and lets you select/deselect records with the keyboard.
# Selected records are added to dns-entries; deselected ones are removed.
#
# Requires: bash, curl, jq

set -u

usage() {
    cat << EOF
Usage: $(basename "$0") -t API_TOKEN -z ZONE_ID [-z ZONE_ID ...] [-f FILE] [-s]

  -t API_TOKEN   Cloudflare API token (needs Zone.DNS read access)
  -z ZONE_ID     Zone ID to fetch records from. Repeat the flag, or separate
                 several IDs with commas, to work with more than one zone.
  -f FILE        dns-entries file to update
                 (default: /srv/cloudflare-ddns/dns-entries)
  -s             Write entries in the single-zone format used by
                 cloudflare-ddns.sh (name id ttl proxied). Only valid with one
                 zone. Without -s, the multi-zone format used by
                 cloudflare-multi-ddns.sh is used (token zone name id ttl proxied).
                 For an existing, non-empty file the format is detected from it.
  -h             Show this help

Controls:  Up/Down or k/j move   Space select/deselect   a select/deselect all
           Enter continue        q quit without changes
EOF
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
cf_api_token=""
zone_ids=()
dns_entries_loc="/srv/cloudflare-ddns/dns-entries"
format=""          # "single" or "multi"
format_flag=""

while getopts ":t:z:f:sh" opt; do
    case $opt in
        t) cf_api_token=$OPTARG ;;
        z) IFS=',' read -r -a _ids <<< "$OPTARG"
           for _id in "${_ids[@]}"; do
               _id=${_id//[[:space:]]/}
               [ -n "$_id" ] && zone_ids+=("$_id")
           done ;;
        f) dns_entries_loc=$OPTARG ;;
        s) format_flag="single" ;;
        h) usage; exit 0 ;;
        :) echo "Option -$OPTARG requires a value." >&2; usage >&2; exit 1 ;;
        *) echo "Unknown option -$OPTARG" >&2; usage >&2; exit 1 ;;
    esac
done

if [ -z "$cf_api_token" ] || [ ${#zone_ids[@]} -eq 0 ]; then
    usage >&2
    exit 1
fi

for cmd in curl jq; do
    if ! command -v "$cmd" > /dev/null 2>&1; then
        echo "Error: '$cmd' is required but not installed." >&2
        exit 1
    fi
done

# jq without carriage returns (jq builds for Windows emit CRLF)
jq() { command jq "$@" | tr -d '\015'; return "${PIPESTATUS[0]}"; }

if [ ! -t 0 ] || [ ! -t 1 ]; then
    echo "Warning: not running in an interactive terminal." >&2
fi

# ---------------------------------------------------------------------------
# Read the existing dns-entries file
# ---------------------------------------------------------------------------
existing_lines=()
if [ -f "$dns_entries_loc" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
        existing_lines+=("$line")
    done < "$dns_entries_loc"
fi

# Detect format from the first non-blank line
detected=""
for line in "${existing_lines[@]+"${existing_lines[@]}"}"; do
    read -r -a f <<< "$line"
    [ ${#f[@]} -eq 0 ] && continue
    case ${#f[@]} in
        4) detected="single" ;;
        6) detected="multi" ;;
        *) echo "Error: could not recognise the format of $dns_entries_loc" >&2
           echo "       (expected 4 or 6 fields per line, found ${#f[@]}: '$line')" >&2
           exit 1 ;;
    esac
    break
done

if [ -n "$detected" ]; then
    if [ -n "$format_flag" ] && [ "$format_flag" != "$detected" ]; then
        echo "Error: -s was given but $dns_entries_loc is in the multi-zone format." >&2
        exit 1
    fi
    format=$detected
else
    format=${format_flag:-multi}
fi

if [ "$format" = "single" ] && [ ${#zone_ids[@]} -gt 1 ]; then
    echo "Error: $dns_entries_loc uses the single-zone format (cloudflare-ddns.sh)," >&2
    echo "       which can't hold records from more than one zone." >&2
    echo "       Use cloudflare-multi-ddns.sh and its format for multiple zones." >&2
    exit 1
fi

# Record IDs already in the file (field 2 in single format, field 4 in multi)
monitored_ids=" "
for line in "${existing_lines[@]+"${existing_lines[@]}"}"; do
    read -r -a f <<< "$line"
    [ ${#f[@]} -eq 0 ] && continue
    if [ "$format" = "single" ]; then
        monitored_ids+="${f[1]:-} "
    else
        monitored_ids+="${f[3]:-} "
    fi
done

# ---------------------------------------------------------------------------
# Fetch A records from Cloudflare
# ---------------------------------------------------------------------------
r_zone=()      # zone id
r_zname=()     # zone name
r_id=()        # record id
r_name=()      # record name (FQDN)
r_content=()   # current IP
r_ttl=()
r_proxied=()
r_monitored=() # 1 if already in dns-entries
r_selected=()  # 1 if selected in the UI

for zone in "${zone_ids[@]}"; do
    page=1
    total_pages=1
    while [ "$page" -le "$total_pages" ]; do
        echo "Fetching A records for zone $zone (page $page)..." >&2
        response=$(curl --silent --show-error \
            "https://api.cloudflare.com/client/v4/zones/$zone/dns_records?type=A&per_page=100&page=$page" \
            -H "Authorization: Bearer $cf_api_token" \
            -H "Content-Type: application/json") || {
            echo "Error: request to Cloudflare failed for zone $zone." >&2
            exit 1
        }

        if [ "$(jq -r '.success // false' <<< "$response" 2> /dev/null)" != "true" ]; then
            echo "Error: Cloudflare returned an error for zone $zone:" >&2
            jq -r '.errors[]? | "  [\(.code)] \(.message)"' <<< "$response" >&2 2> /dev/null \
                || echo "  $response" >&2
            exit 1
        fi

        total_pages=$(jq -r '.result_info.total_pages // 1' <<< "$response")
        [ "$total_pages" -lt 1 ] 2> /dev/null && total_pages=1

        while IFS=$'\t' read -r id name content ttl proxied zname; do
            [ -z "$id" ] && continue
            r_zone+=("$zone")
            r_zname+=("$zname")
            r_id+=("$id")
            r_name+=("$name")
            r_content+=("$content")
            r_ttl+=("$ttl")
            r_proxied+=("$proxied")
            if [[ "$monitored_ids" == *" $id "* ]]; then
                r_monitored+=(1); r_selected+=(1)
            else
                r_monitored+=(0); r_selected+=(0)
            fi
        done < <(jq -r '.result[] | [.id, .name, .content, (.ttl|tostring), (.proxied|tostring), (.zone_name // "")] | @tsv' <<< "$response")

        page=$((page + 1))
    done
done

count=${#r_id[@]}
if [ "$count" -eq 0 ]; then
    echo "No A records found in the given zone(s)."
    exit 0
fi

# ---------------------------------------------------------------------------
# Interactive selection
# ---------------------------------------------------------------------------
# Column widths
w_zone=4; w_name=4; w_ip=2
for ((i = 0; i < count; i++)); do
    [ ${#r_zname[i]} -gt $w_zone ] && w_zone=${#r_zname[i]}
    [ ${#r_name[i]} -gt $w_name ] && w_name=${#r_name[i]}
    [ ${#r_content[i]} -gt $w_ip ] && w_ip=${#r_content[i]}
done
[ $w_zone -gt 30 ] && w_zone=30
[ $w_name -gt 45 ] && w_name=45

ESC=$'\e'
C_RESET="${ESC}[0m"; C_BOLD="${ESC}[1m"; C_DIM="${ESC}[2m"; C_REV="${ESC}[7m"
C_GREEN="${ESC}[32m"; C_YELLOW="${ESC}[33m"; C_RED="${ESC}[31m"

cursor=0
top=0

restore_terminal() {
    printf '%s[?25h%s[?1049l' "$ESC" "$ESC"   # show cursor, leave alternate screen
    stty echo 2> /dev/null
}

trap 'restore_terminal; exit 130' INT TERM
printf '%s[?1049h%s[?25l' "$ESC" "$ESC"       # alternate screen, hide cursor

render() {
    local rows cols height i mark status color line n_sel=0
    rows=$(tput lines 2> /dev/null || echo 24)
    cols=$(tput cols 2> /dev/null || echo 80)
    height=$((rows - 6))
    [ $height -lt 3 ] && height=3

    [ $cursor -lt $top ] && top=$cursor
    [ $cursor -ge $((top + height)) ] && top=$((cursor - height + 1))

    for ((i = 0; i < count; i++)); do [ "${r_selected[i]}" = 1 ] && n_sel=$((n_sel + 1)); done

    printf '%s[H' "$ESC"
    printf '%sSelect the A records to keep updated%s  (%d of %d selected)%s[K\n' \
        "$C_BOLD" "$C_RESET" "$n_sel" "$count" "$ESC"
    printf '%sFile: %s (%s-zone format)%s%s[K\n' "$C_DIM" "$dns_entries_loc" "$format" "$C_RESET" "$ESC"
    line=$(printf '    %-*s  %-*s  %-*s  %-5s  %-7s  %s' \
        "$w_zone" "ZONE" "$w_name" "NAME" "$w_ip" "IP" "TTL" "PROXIED" "STATUS")
    printf '%s%s%s%s[K\n' "$C_BOLD" "${line:0:cols}" "$C_RESET" "$ESC"

    for ((i = top; i < top + height; i++)); do
        if [ $i -ge $count ]; then
            printf '%s[K\n' "$ESC"
            continue
        fi
        [ "${r_selected[i]}" = 1 ] && mark="[x]" || mark="[ ]"
        if [ "${r_monitored[i]}" = 1 ]; then
            if [ "${r_selected[i]}" = 1 ]; then status="monitored"; color=$C_GREEN
            else status="monitored -> remove"; color=$C_RED; fi
        else
            if [ "${r_selected[i]}" = 1 ]; then status="new -> add"; color=$C_YELLOW
            else status="new"; color=$C_YELLOW; fi
        fi
        line=$(printf '%s %-*.*s  %-*.*s  %-*s  %-5s  %-7s  %s' "$mark" \
            "$w_zone" "$w_zone" "${r_zname[i]}" "$w_name" "$w_name" "${r_name[i]}" \
            "$w_ip" "${r_content[i]}" "${r_ttl[i]}" "${r_proxied[i]}" "$status")
        line=${line:0:cols}
        if [ $i -eq $cursor ]; then
            printf '%s%s%s%s[K\n' "$C_REV" "$line" "$C_RESET" "$ESC"
        else
            printf '%s%s%s%s[K\n' "$color" "$line" "$C_RESET" "$ESC"
        fi
    done

    printf '%s[K\n' "$ESC"
    line="Up/Down move  Space select  a all/none  Enter continue  q quit"
    [ $count -gt $height ] && line+="  ($((cursor + 1))/$count)"
    printf '%s%s%s%s[K%s[J' "$C_DIM" "${line:0:cols}" "$C_RESET" "$ESC" "$ESC"
}

result=""
while true; do
    render
    IFS= read -rsn1 key || { result="quit"; break; }
    if [ "$key" = "$ESC" ]; then
        IFS= read -rsn2 -t 1 rest || rest=""
        key+="$rest"
    fi
    case "$key" in
        "${ESC}[A"|"${ESC}OA"|k) [ $cursor -gt 0 ] && cursor=$((cursor - 1)) ;;
        "${ESC}[B"|"${ESC}OB"|j) [ $cursor -lt $((count - 1)) ] && cursor=$((cursor + 1)) ;;
        "${ESC}[H"|g) cursor=0 ;;
        "${ESC}[F"|G) cursor=$((count - 1)) ;;
        " ") [ "${r_selected[cursor]}" = 1 ] && r_selected[cursor]=0 || r_selected[cursor]=1 ;;
        a|A)
            all=1
            for ((i = 0; i < count; i++)); do [ "${r_selected[i]}" = 1 ] || all=0; done
            for ((i = 0; i < count; i++)); do r_selected[i]=$((1 - all)); done ;;
        "") result="done"; break ;;          # Enter
        q|Q) result="quit"; break ;;
    esac
done

restore_terminal
trap - INT TERM

if [ "$result" = "quit" ]; then
    echo "No changes made."
    exit 0
fi

# ---------------------------------------------------------------------------
# Work out and apply the changes
# ---------------------------------------------------------------------------
format_entry() {   # $1 = record index
    local i=$1
    if [ "$format" = "single" ]; then
        echo "${r_name[i]} ${r_id[i]} ${r_ttl[i]} ${r_proxied[i]}"
    else
        echo "$cf_api_token ${r_zone[i]} ${r_name[i]} ${r_id[i]} ${r_ttl[i]} ${r_proxied[i]}"
    fi
}

remove_ids=" "
add_idx=()
for ((i = 0; i < count; i++)); do
    if [ "${r_monitored[i]}" = 1 ] && [ "${r_selected[i]}" = 0 ]; then
        remove_ids+="${r_id[i]} "
    elif [ "${r_monitored[i]}" = 0 ] && [ "${r_selected[i]}" = 1 ]; then
        add_idx+=("$i")
    fi
done

if [ "$remove_ids" = " " ] && [ ${#add_idx[@]} -eq 0 ]; then
    echo "Nothing to change."
    exit 0
fi

echo "Changes to $dns_entries_loc:"
for ((i = 0; i < count; i++)); do
    if [[ "$remove_ids" == *" ${r_id[i]} "* ]]; then
        printf '  %s- %s (%s)%s\n' "$C_RED" "${r_name[i]}" "${r_zname[i]}" "$C_RESET"
    fi
done
for i in "${add_idx[@]+"${add_idx[@]}"}"; do
    printf '  %s+ %s (%s)%s\n' "$C_GREEN" "${r_name[i]}" "${r_zname[i]}" "$C_RESET"
done

printf 'Write these changes? [y/N] '
read -r answer
case "$answer" in
    y|Y|yes|YES) ;;
    *) echo "No changes made."; exit 0 ;;
esac

new_lines=()
for line in "${existing_lines[@]+"${existing_lines[@]}"}"; do
    read -r -a f <<< "$line"
    if [ ${#f[@]} -eq 0 ]; then
        continue                                   # drop blank lines
    fi
    if [ "$format" = "single" ]; then id=${f[1]:-}; else id=${f[3]:-}; fi
    [[ "$remove_ids" == *" $id "* ]] && continue
    new_lines+=("$line")
done
for i in "${add_idx[@]+"${add_idx[@]}"}"; do
    new_lines+=("$(format_entry "$i")")
done

mkdir -p "$(dirname "$dns_entries_loc")" || exit 1
if [ -f "$dns_entries_loc" ]; then
    cp "$dns_entries_loc" "$dns_entries_loc.bak" || exit 1
    echo "Backed up the previous file to $dns_entries_loc.bak"
fi

# Every line ends in a newline: the ddns scripts' `while read` skips an
# unterminated last line.
tmp_file="$dns_entries_loc.tmp.$$"
( umask 077; : > "$tmp_file" ) || exit 1
for line in "${new_lines[@]+"${new_lines[@]}"}"; do
    printf '%s\n' "$line" >> "$tmp_file"
done
mv "$tmp_file" "$dns_entries_loc" || exit 1

echo "Updated $dns_entries_loc (${#new_lines[@]} entries)."
echo "Delete the IP record file (default /tmp/ip-record) to push the current IP to new entries on the next run."
