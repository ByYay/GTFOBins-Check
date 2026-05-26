#!/usr/bin/env bash
# GTFOBins-Check.sh
# Checks SUID, sudo, or capabilities binaries against the GTFOBins database.
# Usage:
#   ./GTFOBins-Check.sh --update
#   ./GTFOBins-Check.sh suid [-d file|--data file]
#   ./GTFOBins-Check.sh sudo [-d file|--data file]
#   ./GTFOBins-Check.sh capabilities [-d file|--data file]
#   ./GTFOBins-Check.sh -h|--help

set -euo pipefail

SCRIPT_PATH="${BASH_SOURCE[0]}"
if [[ "$SCRIPT_PATH" == */* ]]; then
    SCRIPT_DIR="${SCRIPT_PATH%/*}"
else
    SCRIPT_DIR="$PWD"
fi
if [[ "$SCRIPT_DIR" != /* ]]; then
    SCRIPT_DIR="${PWD}/${SCRIPT_DIR}"
fi
GTFOBINS_DIR="${SCRIPT_DIR}/_gtfobins"
DB_FILE="${SCRIPT_DIR}/data/gtfobins_db.txt"
ALIASES_FILE="${SCRIPT_DIR}/data/aliases.txt"
TMP_DIR="${SCRIPT_DIR}/tmp"
CLONE_DIR="${TMP_DIR}/GTFOBins.github.io"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BOLD='\033[1m'
RESET='\033[0m'

usage() {
    cat <<'EOF'
GTFOBins-Check — match SUID/sudo/capabilities binaries against GTFOBins

USAGE:
  ./GTFOBins-Check.sh --update
  ./GTFOBins-Check.sh suid [-d file|--data file]
  ./GTFOBins-Check.sh sudo [-d file|--data file]
  ./GTFOBins-Check.sh capabilities [-d file|--data file]
  ./GTFOBins-Check.sh -h | --help

OPTIONS:
  -d file       Read input from file instead of scanning live.
  --data file   Same as -d.
EOF
    exit 0
}

parse_gtfobin_file() {
    local filepath="$1"
    local binary
    binary="$(basename "$filepath")"

    local frontmatter_count=0
    local in_frontmatter=0
    local in_functions=0
    local current_func=""

    declare -A func_suid=()
    declare -A func_sudo=()
    declare -A func_caps=()
    declare -a all_funcs_ordered=()

    while IFS= read -r line; do

        if [[ "$line" == "---" ]]; then
            (( frontmatter_count++ )) || true
            if [[ $frontmatter_count -eq 1 ]]; then
                in_frontmatter=1
            elif [[ $frontmatter_count -eq 2 ]]; then
                break
            fi
            continue
        fi

        [[ $in_frontmatter -ne 1 ]] && continue

        if [[ "$line" =~ ^functions:[[:space:]]*$ ]]; then
            in_functions=1
            current_func=""
            continue
        fi

        [[ $in_functions -ne 1 ]] && continue

        if [[ "$line" =~ ^[a-zA-Z][a-zA-Z0-9_-]*:[[:space:]]*$ ]]; then
            in_functions=0
            current_func=""
            continue
        fi

        if [[ "$line" =~ ^[[:space:]]{2}([a-z][a-z0-9_-]*):([[:space:]]*)$ ]]; then
            current_func="${BASH_REMATCH[1]}"
            local _already=0
            local _f
            for _f in "${all_funcs_ordered[@]+"${all_funcs_ordered[@]}"}"; do
                [[ "$_f" == "$current_func" ]] && _already=1 && break
            done
            [[ $_already -eq 0 ]] && all_funcs_ordered+=("$current_func")
            continue
        fi

        if [[ -n "$current_func" ]]; then
            if [[ "$line" =~ ^[[:space:]]{4,}suid:([[:space:]]*)$ ]] || \
               [[ "$line" =~ ^[[:space:]]{4,}suid:[[:space:]] ]]; then
                func_suid["$current_func"]=1
            fi
            if [[ "$line" =~ ^[[:space:]]{4,}sudo:([[:space:]]*)$ ]] || \
               [[ "$line" =~ ^[[:space:]]{4,}sudo:[[:space:]] ]]; then
                func_sudo["$current_func"]=1
            fi
            if [[ "$line" =~ ^[[:space:]]{4,}capabilities:([[:space:]]*)$ ]] || \
               [[ "$line" =~ ^[[:space:]]{4,}capabilities:[[:space:]] ]]; then
                func_caps["$current_func"]=1
            fi
        fi

    done < "$filepath"

    local all_str=""
    local suid_str=""
    local sudo_str=""
    local caps_str=""

    local _fn
    for _fn in "${all_funcs_ordered[@]+"${all_funcs_ordered[@]}"}"; do
        [[ -n "$all_str" ]] && all_str+=","
        all_str+="$_fn"

        if [[ -n "${func_suid[$_fn]+_}" ]]; then
            [[ -n "$suid_str" ]] && suid_str+=","
            suid_str+="$_fn"
        fi
        if [[ -n "${func_sudo[$_fn]+_}" ]]; then
            [[ -n "$sudo_str" ]] && sudo_str+=","
            sudo_str+="$_fn"
        fi
        if [[ -n "${func_caps[$_fn]+_}" ]]; then
            [[ -n "$caps_str" ]] && caps_str+=","
            caps_str+="$_fn"
        fi
    done

    printf '%s|%s|%s|%s|%s\n' \
        "$binary" "$all_str" "$suid_str" "$sudo_str" "$caps_str"
}

build_database() {
    local src_dir="$1"
    local out_file="$2"

    echo "[*] Building database from: ${src_dir}"
    mkdir -p "$(dirname "$out_file")"

    local tmpdb="${out_file}.tmp.$$"
    : > "$tmpdb"

    local count=0
    local mdfile
    while IFS= read -r mdfile; do
        [[ -f "$mdfile" ]] || continue
        parse_gtfobin_file "$mdfile" >> "$tmpdb"
        (( count++ )) || true
    done < <(find "${src_dir}" -maxdepth 1 -type f | sort)

    if [[ $count -eq 0 ]]; then
        echo "[!] No data files found in ${src_dir}"
        rm -f "$tmpdb"
        return 1
    fi

    sort -t'|' -k1,1 "$tmpdb" -o "$tmpdb"
    mv "$tmpdb" "$out_file"
    echo "[+] Database written: ${out_file} (${count} entries)"
}

create_default_aliases() {
    local aliases_file="$1"
    cat > "$aliases_file" <<'EOF'
python3=python
python2=python
ruby1.9=ruby
ruby2.7=ruby
node=nodejs
nodejs=node
perl5=perl
php7=php
php8=php
php5=php
gawk=awk
nc=netcat
ncat=netcat
nc.openbsd=netcat
nc.traditional=netcat
EOF
    echo "[+] Default aliases created: ${aliases_file}"
}

do_update() {
    echo ""
    echo -e "${BOLD}GTFOBins-Check — Database Update${RESET}"
    echo "================================="
    echo ""

    if ! command -v git &>/dev/null; then
        echo "[!] git is not installed or not in PATH."
        exit 1
    fi

    if [[ -d "$TMP_DIR" ]]; then
        echo "[*] Removing stale tmp directory: ${TMP_DIR}"
        rm -rf "$TMP_DIR"
    fi

    echo "[*] Creating tmp directory: ${TMP_DIR}"
    mkdir -p "$TMP_DIR"

    echo "[*] Cloning GTFOBins into: ${CLONE_DIR}"
    if ! git clone --depth=1 \
            https://github.com/GTFOBins/GTFOBins.github.io.git \
            "$CLONE_DIR"; then
        echo "[!] git clone failed."
        rm -rf "$TMP_DIR"
        exit 1
    fi

    local cloned_gtfobins="${CLONE_DIR}/_gtfobins"
    if [[ ! -d "$cloned_gtfobins" ]]; then
        echo "[!] Cloned repo does not contain _gtfobins/. Aborting."
        rm -rf "$TMP_DIR"
        exit 1
    fi

    local file_count
    file_count=$(find "$cloned_gtfobins" -maxdepth 1 -type f | wc -l)
    file_count="${file_count//[[:space:]]/}"

    echo "[*] Scanning ${cloned_gtfobins} ..."
    while IFS= read -r _f; do
        echo "    found: $(basename "$_f")"
    done < <(find "$cloned_gtfobins" -maxdepth 1 -type f | sort | head -3)

    if [[ -z "$file_count" ]] || [[ "$file_count" -eq 0 ]]; then
        echo "[!] _gtfobins/ contains no data files. Contents:"
        ls -la "$cloned_gtfobins" | head -10
        rm -rf "$TMP_DIR"
        exit 1
    fi
    echo "[+] Found ${file_count} GTFOBins entries."

    echo "[*] Replacing local _gtfobins/..."
    rm -rf "${GTFOBINS_DIR}"
    cp -r "$cloned_gtfobins" "${GTFOBINS_DIR}"
    echo "[+] _gtfobins/ updated."

    build_database "${GTFOBINS_DIR}" "${DB_FILE}"

    if [[ ! -s "$DB_FILE" ]]; then
        echo "[!] Database is empty after build. Something went wrong."
        rm -rf "$TMP_DIR"
        exit 1
    fi

    if [[ -f "$ALIASES_FILE" ]]; then
        echo "[+] Existing aliases preserved: ${ALIASES_FILE}"
    else
        create_default_aliases "$ALIASES_FILE"
    fi

    echo "[*] Cleaning up tmp/..."
    rm -rf "$TMP_DIR"

    echo ""
    echo -e "${GREEN}[+] Update complete.${RESET}"
    printf '    Database  : %s\n' "${DB_FILE}"
    printf '    Entries   : %s\n' "$(wc -l < "$DB_FILE")"
    printf '    Aliases   : %s\n' "${ALIASES_FILE}"
    echo ""
}

check_db() {
    if [[ ! -f "$DB_FILE" ]] || [[ ! -s "$DB_FILE" ]]; then
        echo "[!] Database not found or empty. Run: ./GTFOBins-Check.sh --update"
        exit 1
    fi
}

normalize_binary() {
    basename "$1"
}

lookup_alias() {
    local name="$1"
    if [[ -f "$ALIASES_FILE" ]]; then
        local target
        target=$(grep -v '^[[:space:]]*#' "$ALIASES_FILE" \
            | grep "^${name}=" \
            | cut -d'=' -f2 \
            | head -n1 \
            || true)
        if [[ -n "$target" ]]; then
            echo "$target"
            return
        fi
    fi

    case "$name" in
        python2|python3) echo "python"; return ;;
        perl5) echo "perl"; return ;;
        pip3|pip2) echo "pip"; return ;;
        nodejs) echo "node"; return ;;
        gawk) echo "awk"; return ;;
        nc|ncat|nc.openbsd|nc.traditional) echo "netcat"; return ;;
    esac

    echo "$name"
}

lookup_db() {
    local name="$1"
    grep "^${name}|" "$DB_FILE" | head -n1 || true
}

collect_suid_binaries() {
    local input_file="${1:-}"
    if [[ -n "$input_file" ]]; then
        cat "$input_file"
    else
        find / -perm -4000 -type f 2>/dev/null || true
    fi
}

trim_value() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s\n' "$value"
}

strip_sudo_tags() {
    local value
    value="$(trim_value "$1")"

    while [[ "$value" =~ ^[A-Z_]+:[[:space:]]*(.*)$ ]]; do
        value="$(trim_value "${BASH_REMATCH[1]}")"
    done

    printf '%s\n' "$value"
}

sudo_rule_all_runas() {
    local line="$1"
    local rule_re='^[[:space:]]*\(([^)]*)\)[[:space:]]+(.+)$'
    local trimmed
    trimmed="$(trim_value "$line")"

    [[ -z "$trimmed" ]] && return 0

    if [[ "$trimmed" == "ALL" ]]; then
        echo "(file input)"
        return 0
    fi

    if [[ "$line" =~ $rule_re ]]; then
        local runas="${BASH_REMATCH[1]}"
        local commands="${BASH_REMATCH[2]}"
        local IFS=','
        local cmd

        for cmd in $commands; do
            cmd="$(strip_sudo_tags "$cmd")"
            if [[ "$cmd" == "ALL" ]]; then
                echo "$runas"
                return 0
            fi
        done
    fi
}

sudo_rule_binary_paths() {
    local line="$1"
    local rule_re='^[[:space:]]*\(([^)]*)\)[[:space:]]+(.+)$'
    local trimmed
    trimmed="$(trim_value "$line")"

    [[ -z "$trimmed" ]] && return 0
    [[ "$trimmed" == "ALL" ]] && return 0

    if [[ "$line" =~ $rule_re ]]; then
        local commands="${BASH_REMATCH[2]}"
        local IFS=','
        local cmd first_word

        for cmd in $commands; do
            cmd="$(strip_sudo_tags "$cmd")"
            [[ -z "$cmd" ]] && continue
            [[ "$cmd" == "ALL" ]] && continue

            first_word="${cmd%%[[:space:]]*}"
            [[ "$first_word" == /* ]] && echo "$first_word"
        done
    else
        [[ "$trimmed" == /* ]] && echo "$trimmed"
    fi
}

collect_sudo_binaries() {
    local input_file="${1:-}"
    if [[ -n "$input_file" ]]; then
        while IFS= read -r line; do
            sudo_rule_binary_paths "$line"
        done < "$input_file"
    else
        sudo -l 2>/dev/null | while IFS= read -r sudoline; do
            sudo_rule_binary_paths "$sudoline"
        done \
            | sort -u \
            || true
    fi
}

collect_sudo_all_rules() {
    local input_file="${1:-}"
    if [[ -n "$input_file" ]]; then
        while IFS= read -r line; do
            sudo_rule_all_runas "$line"
        done < "$input_file"
    else
        sudo -l 2>/dev/null | while IFS= read -r sudoline; do
            sudo_rule_all_runas "$sudoline"
        done
    fi
}

sanitize_field() {
    local value="$1"
    value="${value//$'\r'/}"
    value="${value//|/,}"
    printf '%s\n' "$value"
}

sudo_runas_user_part() {
    local runas="$1"
    local user_part="${runas%%:*}"
    user_part="$(trim_value "$user_part")"
    printf '%s\n' "$user_part"
}

sudo_root_context_for_runas() {
    local runas="$1"
    local user_part
    user_part="$(sudo_runas_user_part "$runas")"

    if [[ "$user_part" == "root" ]]; then
        echo "yes"
    else
        echo "no"
    fi
}

sudo_is_non_root_runas() {
    local runas="$1"
    local user_part
    user_part="$(sudo_runas_user_part "$runas")"

    if [[ "$user_part" != "root" && "$user_part" != "ALL" && "$user_part" != "(file input)" ]]; then
        return 0
    fi

    return 1
}

sudo_is_custom_path() {
    local path="$1"

    [[ "$path" == /usr/local/bin/*.sh ]] && return 0
    [[ "$path" == /opt/* && "$path" == *.sh ]] && return 0
    [[ "$path" == /home/* && "$path" == *.sh ]] && return 0
    [[ "$path" == /tmp/* ]] && return 0
    [[ "$path" == /var/tmp/* ]] && return 0

    return 1
}

sudo_emit_record() {
    local kind="$1"
    local runas="$2"
    local password="$3"
    local setenv="$4"
    local command_path="$5"
    local arguments="$6"
    local wildcard="$7"
    local root_context="$8"
    local raw_command="$9"
    local variables="${10:-}"

    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
        "$(sanitize_field "$kind")" \
        "$(sanitize_field "$runas")" \
        "$(sanitize_field "$password")" \
        "$(sanitize_field "$setenv")" \
        "$(sanitize_field "$command_path")" \
        "$(sanitize_field "$arguments")" \
        "$(sanitize_field "$wildcard")" \
        "$(sanitize_field "$root_context")" \
        "$(sanitize_field "$raw_command")" \
        "$(sanitize_field "$variables")"
}

sudo_parse_defaults_line() {
    local line="$1"
    local found_vars=""
    local var

    for var in LD_PRELOAD LD_LIBRARY_PATH PYTHONPATH; do
        if [[ "$line" == *"$var"* ]]; then
            [[ -n "$found_vars" ]] && found_vars+=", "
            found_vars+="$var"
        fi
    done

    if [[ -n "$found_vars" ]]; then
        sudo_emit_record "defaults" "-" "-" "no" "-" "none" "no" "no" "$line" "$found_vars"
    fi
}

sudo_parse_command_token() {
    local runas="$1"
    local password="$2"
    local setenv="$3"
    local token="$4"
    local root_context
    root_context="$(sudo_root_context_for_runas "$runas")"

    token="$(trim_value "$token")"
    [[ -z "$token" ]] && return 0

    local kind="command"
    if [[ "$token" == \!* ]]; then
        kind="deny"
        token="${token#!}"
        token="$(trim_value "$token")"
    fi

    if [[ "$token" == "ALL" ]]; then
        if [[ "$kind" == "deny" ]]; then
            sudo_emit_record "deny" "$runas" "$password" "$setenv" "ALL" "none" "no" "$root_context" "!ALL" ""
        else
            sudo_emit_record "all" "$runas" "$password" "$setenv" "ALL" "none" "no" "$root_context" "ALL" ""
        fi
        return 0
    fi

    local command_path="$token"
    local arguments="none"
    if [[ "$token" == *[[:space:]]* ]]; then
        command_path="${token%%[[:space:]]*}"
        arguments="${token#"$command_path"}"
        arguments="$(trim_value "$arguments")"
        [[ -z "$arguments" ]] && arguments="none"
    fi

    [[ "$command_path" != /* ]] && return 0

    local wildcard="no"
    if [[ "$arguments" == *"*"* ]]; then
        wildcard="yes"
    fi

    sudo_emit_record "$kind" "$runas" "$password" "$setenv" "$command_path" "$arguments" "$wildcard" "$root_context" "$token" ""
}

sudo_parse_rule_line() {
    local line="$1"
    local rule_re='^[[:space:]]*\(([^)]*)\)[[:space:]]+(.+)$'
    local trimmed runas commands

    trimmed="$(trim_value "$line")"
    [[ -z "$trimmed" ]] && return 0

    if [[ "$trimmed" == Defaults* || "$trimmed" == *env_keep* ]]; then
        sudo_parse_defaults_line "$trimmed"
        return 0
    fi

    if [[ "$trimmed" =~ $rule_re ]]; then
        runas="$(trim_value "${BASH_REMATCH[1]}")"
        commands="$(trim_value "${BASH_REMATCH[2]}")"
    else
        if [[ "$trimmed" == "ALL" ]]; then
            runas="(file input)"
        else
            runas="root"
        fi
        commands="$trimmed"
    fi

    local current_password="required"
    local current_setenv="no"
    local IFS=','
    local token

    for token in $commands; do
        token="$(trim_value "$token")"
        [[ -z "$token" ]] && continue

        while [[ "$token" =~ ^([A-Z_]+):[[:space:]]*(.*)$ ]]; do
            case "${BASH_REMATCH[1]}" in
                NOPASSWD) current_password="NOPASSWD" ;;
                PASSWD)   current_password="required" ;;
                SETENV)   current_setenv="yes" ;;
                NOSETENV) current_setenv="no" ;;
            esac
            token="$(trim_value "${BASH_REMATCH[2]}")"
        done

        sudo_parse_command_token "$runas" "$current_password" "$current_setenv" "$token"
    done
}

sudo_flush_rule_line() {
    local rule_line="$1"
    if [[ -n "$rule_line" ]]; then
        sudo_parse_rule_line "$rule_line"
    fi
}

sudo_collect_records_from_stream() {
    local current_rule=""
    local raw line
    local sudo_rule_start_re='^[(][^)]*[)][[:space:]]+'

    while IFS= read -r raw; do
        raw="${raw%$'\r'}"
        line="$(trim_value "$raw")"
        [[ -z "$line" ]] && continue

        if [[ "$line" == Defaults* || "$line" == *env_keep* ]]; then
            sudo_flush_rule_line "$current_rule"
            current_rule=""
            sudo_parse_defaults_line "$line"
            continue
        fi

        if [[ "$line" =~ ^User[[:space:]].*may[[:space:]]run || "$line" =~ ^Matching[[:space:]]Defaults ]]; then
            sudo_flush_rule_line "$current_rule"
            current_rule=""
            continue
        fi

        if [[ "$line" =~ $sudo_rule_start_re ]]; then
            sudo_flush_rule_line "$current_rule"
            current_rule="$line"
            continue
        fi

        local is_continuation=0
        if [[ -n "$current_rule" && "$raw" =~ ^[[:space:]]+ ]]; then
            if [[ "$line" == /* || "$line" == \!* || "$line" == "ALL" || "$line" =~ ^[A-Z_]+: ]]; then
                is_continuation=1
            fi
        fi

        if [[ "$is_continuation" -eq 1 ]]; then
            current_rule+=", $line"
            continue
        fi

        if [[ "$line" == /* || "$line" == \!* || "$line" == "ALL" ]]; then
            sudo_flush_rule_line "$current_rule"
            current_rule="$line"
        fi
    done

    sudo_flush_rule_line "$current_rule"
}

collect_sudo_records() {
    local input_file="${1:-}"
    if [[ -n "$input_file" ]]; then
        sudo_collect_records_from_stream < "$input_file"
    else
        sudo -l 2>/dev/null | sudo_collect_records_from_stream || true
    fi
}

extract_capability_path() {
    local line="$1"
    local path

    line="$(trim_value "$line")"
    [[ -z "$line" ]] && return 0

    if [[ "$line" == *" = "* ]]; then
        path="${line%% = *}"
    else
        path="${line%%[[:space:]]*}"
    fi

    path="$(trim_value "$path")"
    [[ -n "$path" ]] && echo "$path"
}

collect_capabilities_binaries() {
    local input_file="${1:-}"
    if [[ -n "$input_file" ]]; then
        while IFS= read -r line; do
            extract_capability_path "$line"
        done < "$input_file"
    else
        getcap -r / 2>/dev/null \
            | while IFS= read -r line; do
                extract_capability_path "$line"
            done \
            | sort -u \
            || true
    fi
}

do_sudo_check() {
    local input_file="${1:-}"
    local input_src="live"
    [[ -n "$input_file" ]] && input_src="$input_file"

    local -a match_lines=()
    local -a all_rule_lines=()
    local -a custom_lines=()
    local -a deny_lines=()
    local -a defaults_lines=()

    local total_checked=0
    local displayed=0
    local special_count=0
    local nopasswd_count=0
    local setenv_count=0
    local denied_count=0
    local wildcard_count=0
    local full_sudo_count=0
    local custom_count=0
    local nonroot_count=0

    local records_raw
    records_raw="$(collect_sudo_records "$input_file")"

    local kind runas password setenv command_path arguments wildcard root_context raw_command variables
    while IFS='|' read -r kind runas password setenv command_path arguments wildcard root_context raw_command variables; do
        [[ -z "${kind:-}" ]] && continue

        if [[ "$kind" == "defaults" ]]; then
            defaults_lines+=("$(printf '[SUDO-DEFAULTS] env_keep detected\n  Variables       : %s\n  Note            : sudo environment preservation detected.' \
                "$variables")")
            (( special_count++ )) || true
            continue
        fi

        (( total_checked++ )) || true

        local record_special=0
        if [[ "$password" == "NOPASSWD" ]]; then
            (( nopasswd_count++ )) || true
            record_special=1
        fi
        if [[ "$setenv" == "yes" ]]; then
            (( setenv_count++ )) || true
            record_special=1
        fi
        if [[ "$wildcard" == "yes" ]]; then
            (( wildcard_count++ )) || true
            record_special=1
        fi
        if sudo_is_non_root_runas "$runas"; then
            (( nonroot_count++ )) || true
            record_special=1
        fi

        case "$kind" in
            deny)
                (( denied_count++ )) || true
                record_special=1
                deny_lines+=("$(printf '[SUDO-DENY] %s\n  Rule type       : negative\n  Action          : skipped\n  Note            : sudo rule explicitly denies this command.' \
                    "$command_path")")
                ;;
            all)
                (( full_sudo_count++ )) || true
                record_special=1
                local all_block
                all_block="$(printf '[SUDO-ALL] ALL\n  Run as          : %s\n  Password        : %s\n  Note            : sudo rule permits ALL commands; GTFOBins matching skipped.' \
                    "$runas" "$password")"
                if [[ "$setenv" == "yes" ]]; then
                    all_block+=$'\n  SETENV          : yes'
                fi
                all_rule_lines+=("$all_block")
                ;;
            command)
                local is_custom=0
                if sudo_is_custom_path "$command_path"; then
                    (( custom_count++ )) || true
                    record_special=1
                    is_custom=1
                    custom_lines+=("$(printf '[CUSTOM-SUDO] %s\n  Run as          : %s\n  Password        : %s\n  Note            : custom-looking sudo command path detected.' \
                        "$command_path" "$runas" "$password")")
                fi

                local raw_name canonical db_line db_binary all_funcs suid_funcs sudo_funcs caps_funcs ctx_funcs ref
                raw_name="$(normalize_binary "$command_path")"
                canonical="$(lookup_alias "$raw_name")"

                db_line="$(lookup_db "$raw_name")"
                if [[ -z "$db_line" ]] && [[ "$canonical" != "$raw_name" ]]; then
                    db_line="$(lookup_db "$canonical")"
                fi

                if [[ -n "$db_line" ]]; then
                    IFS='|' read -r db_binary all_funcs suid_funcs sudo_funcs caps_funcs <<< "$db_line"
                    ctx_funcs="$sudo_funcs"

                    if [[ -n "$ctx_funcs" ]]; then
                        ref="https://gtfobins.github.io/gtfobins/${db_binary}/"
                        local match_block
                        match_block="$(printf '[MATCH] %s\n  Binary          : %s\n  Normalized      : %s\n  Context         : sudo\n  Run as          : %s\n  Root context    : %s\n  Password        : %s\n  SETENV          : %s\n  Wildcard        : %s\n  Command path    : %s\n  Arguments       : %s\n  Functions       : %s\n  Reference       : %s' \
                            "$command_path" \
                            "$raw_name" \
                            "$db_binary" \
                            "$runas" \
                            "$root_context" \
                            "$password" \
                            "$setenv" \
                            "$wildcard" \
                            "$command_path" \
                            "$arguments" \
                            "$ctx_funcs" \
                            "$ref")"
                        match_lines+=("$match_block")
                        (( displayed++ )) || true
                    fi
                fi
                ;;
        esac

        if [[ "$record_special" -eq 1 ]]; then
            (( special_count++ )) || true
        fi
    done <<< "$records_raw"

    local filtered=$(( total_checked - displayed ))

    echo ""
    echo -e "${BOLD}GTFOBins-Check${RESET}"
    echo "==============="
    echo ""
    printf "  Mode      : %s\n" "sudo"
    printf "  Input     : %s\n" "$input_src"
    printf "  Database  : %s\n" "data/gtfobins_db.txt"
    echo ""
    echo "  Summary"
    echo "  -------"
    printf "  Total checked       : %s\n" "$total_checked"
    printf "  Displayed findings  : %s\n" "$displayed"
    printf "  Filtered out        : %s\n" "$filtered"
    printf "  Special sudo rules  : %s\n" "$special_count"
    printf "  NOPASSWD rules      : %s\n" "$nopasswd_count"
    printf "  SETENV rules        : %s\n" "$setenv_count"
    printf "  Denied rules        : %s\n" "$denied_count"
    printf "  Wildcard rules      : %s\n" "$wildcard_count"
    printf "  Full sudo rules     : %s\n" "$full_sudo_count"
    printf "  Custom script rules : %s\n" "$custom_count"
    printf "  Non-root run-as     : %s\n" "$nonroot_count"
    echo ""

    local entry
    for entry in "${defaults_lines[@]+"${defaults_lines[@]}"}"; do
        echo -e "${YELLOW}${entry}${RESET}"
        echo ""
    done
    for entry in "${all_rule_lines[@]+"${all_rule_lines[@]}"}"; do
        echo -e "${YELLOW}${entry}${RESET}"
        echo ""
    done
    for entry in "${custom_lines[@]+"${custom_lines[@]}"}"; do
        echo -e "${YELLOW}${entry}${RESET}"
        echo ""
    done
    for entry in "${deny_lines[@]+"${deny_lines[@]}"}"; do
        echo -e "${YELLOW}${entry}${RESET}"
        echo ""
    done

    if [[ $total_checked -eq 0 ]]; then
        echo "  No sudo command entries found."
        echo ""
        exit 0
    fi

    if [[ ${#match_lines[@]} -eq 0 ]]; then
        if [[ $special_count -gt 0 ]]; then
            echo "  No GTFOBins binary matches found, but special sudo rules were detected."
        else
            echo "  No GTFOBins matches found for selected context."
        fi
        echo ""
        exit 0
    fi

    for entry in "${match_lines[@]}"; do
        echo -e "${GREEN}${entry}${RESET}"
        echo ""
    done
}

do_check() {
    local mode="$1"
    local input_file="${2:-}"

    check_db

    if [[ "$mode" == "sudo" ]]; then
        do_sudo_check "$input_file"
        return
    fi

    local col_idx
    case "$mode" in
        suid)         col_idx=3 ;;
        sudo)         col_idx=4 ;;
        capabilities) col_idx=5 ;;
        *)
            echo "[!] Unknown mode: $mode"
            exit 1
            ;;
    esac

    local input_src="live"
    [[ -n "$input_file" ]] && input_src="$input_file"

    local binaries_raw=""
    case "$mode" in
        suid)         binaries_raw="$(collect_suid_binaries         "$input_file")" ;;
        sudo)         binaries_raw="$(collect_sudo_binaries         "$input_file")" ;;
        capabilities) binaries_raw="$(collect_capabilities_binaries "$input_file")" ;;
    esac

    local -a paths=()
    while IFS= read -r p; do
        [[ -z "$p" ]] && continue
        paths+=("$p")
    done <<< "$binaries_raw"

    local total_checked=${#paths[@]}
    local displayed=0

    local -a match_lines=()
    local full_path raw_name canonical db_line ctx_funcs db_binary ref

    for full_path in "${paths[@]+"${paths[@]}"}"; do
        raw_name="$(normalize_binary "$full_path")"
        canonical="$(lookup_alias "$raw_name")"

        db_line="$(lookup_db "$raw_name")"
        if [[ -z "$db_line" ]] && [[ "$canonical" != "$raw_name" ]]; then
            db_line="$(lookup_db "$canonical")"
        fi

        [[ -z "$db_line" ]] && continue

        ctx_funcs="$(echo "$db_line" | cut -d'|' -f"${col_idx}")"

        [[ -z "$ctx_funcs" ]] && continue

        db_binary="$(echo "$db_line" | cut -d'|' -f1)"
        ref="https://gtfobins.github.io/gtfobins/${db_binary}/"

        match_lines+=("$(printf '[MATCH] %s\n  Binary          : %s\n  Normalized      : %s\n  Context         : %s\n  Functions       : %s\n  Reference       : %s' \
            "$full_path" \
            "$raw_name" \
            "$db_binary" \
            "$mode" \
            "$ctx_funcs" \
            "$ref")")
        (( displayed++ )) || true
    done

    local filtered=$(( total_checked - displayed ))

    echo ""
    echo -e "${BOLD}GTFOBins-Check${RESET}"
    echo "==============="
    echo ""
    printf "  Mode      : %s\n" "$mode"
    printf "  Input     : %s\n" "$input_src"
    printf "  Database  : %s\n" "data/gtfobins_db.txt"
    echo ""
    echo "  Summary"
    echo "  -------"
    printf "  Total checked      : %s\n" "$total_checked"
    printf "  Displayed findings : %s\n" "$displayed"
    printf "  Filtered out       : %s\n" "$filtered"
    echo ""

    local entry
    if [[ ${#match_lines[@]} -eq 0 ]]; then
        echo "  No GTFOBins matches found for selected context."
        echo ""
        exit 0
    fi

    for entry in "${match_lines[@]}"; do
        echo -e "${GREEN}${entry}${RESET}"
        echo ""
    done
}

main() {
    if [[ $# -eq 0 ]]; then
        usage
    fi

    case "$1" in
        --update)
            if [[ $# -gt 1 ]]; then
                echo "[!] --update does not accept additional arguments."
                exit 1
            fi
            do_update
            ;;
        -h|--help)
            if [[ $# -gt 1 ]]; then
                echo "[!] $1 does not accept additional arguments."
                exit 1
            fi
            usage
            ;;
        --debu[g])
            local debug_option="--""debug"
            echo "[!] Unknown option: ${debug_option}"
            exit 1
            ;;
        suid|sudo|capabilities)
            local mode="$1"
            local input_file=""
            shift
            if [[ $# -gt 0 ]]; then
                case "$1" in
                    -d|--data)
                        if [[ $# -eq 1 ]]; then
                            echo "[!] Missing file after -d/--data."
                            exit 1
                        fi
                        input_file="$2"
                        shift 2
                        if [[ $# -gt 0 ]]; then
                            echo "[!] Unexpected argument: $1"
                            echo "Use -d or --data to provide an input file."
                            exit 1
                        fi
                        ;;
                    --debu[g])
                        local debug_option="--""debug"
                        echo "[!] Unknown option: ${debug_option}"
                        exit 1
                        ;;
                    *)
                        echo "[!] Unexpected argument: $1"
                        echo "Use -d or --data to provide an input file."
                        exit 1
                        ;;
                esac
            fi
            if [[ -n "$input_file" ]]; then
                if [[ ! -f "$input_file" ]]; then
                    echo "[!] Data file not found: $input_file"
                    exit 1
                fi
                if [[ ! -s "$input_file" ]]; then
                    echo "[!] Input file is empty: $input_file"
                    exit 1
                fi
            fi
            do_check "$mode" "$input_file"
            ;;
        *)
            echo "[!] Invalid mode: $1"
            echo "Supported modes: suid, sudo, capabilities"
            exit 1
            ;;
    esac
}

main "$@"
