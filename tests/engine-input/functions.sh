# Minimal stand-in for OpenWrt's /lib/functions.sh, over the flat config in
# $CFG: one section per line, "type|name|opt=value|opt=value", with ~ for a
# space inside a value. Also defines a uci that reads the same file.
config_load() { :; }
_cfg_val() { # section option
    awk -F'|' -v s="$1" -v o="$2" '$2 == s { for (i = 3; i <= NF; i++) { split($i, kv, "="); if (kv[1] == o) { v = substr($i, length(o) + 2); gsub(/~/, " ", v); print v; exit } } }' "$CFG"
}
config_get() { # var section option [default]
    local _v; _v=$(_cfg_val "$2" "$3"); [ -n "$_v" ] || _v="$4"
    eval "$1=\$_v"
}
config_get_bool() {
    local _v; _v=$(_cfg_val "$2" "$3"); [ -n "$_v" ] || _v="$4"
    case "$_v" in 1|on|true|yes|enabled) eval "$1=1" ;; *) eval "$1=0" ;; esac
}
config_foreach() { # callback type
    local _s
    for _s in $(awk -F'|' -v t="$2" '$1 == t { print $2 }' "$CFG"); do "$1" "$_s"; done
}
uci() {
    [ "$1" = -q ] && shift
    case "$1" in
        get) case "$2" in
                nft-limiter.@device\[*\].*)
                    _n=${2#*\[}; _n=${_n%%\]*}; _o=${2##*.}
                    _s=$(awk -F'|' -v n="$_n" '$1 == "device" { if (c++ == n) { print $2; exit } }' "$CFG")
                    [ -n "$_s" ] || return 1; _v=$(_cfg_val "$_s" "$_o") ;;
                nft-limiter.@nft-limiter\[0\].*)
                    _o=${2##*.}; _s=$(awk -F'|' '$1 == "nft-limiter" { print $2; exit }' "$CFG")
                    [ -n "$_s" ] || return 1; _v=$(_cfg_val "$_s" "$_o") ;;
                nft-limiter.*)
                    _r=${2#nft-limiter.}; _s=${_r%%.*}
                    grep -q "^[a-z-]*|$_s|\|^[a-z-]*|$_s\$" "$CFG" || return 1
                    case "$_r" in *.*) _v=$(_cfg_val "$_s" "${_r#*.}") ;; *) echo "$_s"; return 0 ;; esac ;;
                *) return 1 ;;
             esac
             [ -n "$_v" ] && { echo "$_v"; return 0; }; return 1 ;;
        changes) cat "${UCI_CHANGES:-/dev/null}" ;;
        commit) echo "commit $*" >> "$LOG" ;;
        set) _r=${2#nft-limiter.}; _s=${_r%%.*}; _kv=${_r#*.}; _k=${_kv%%=*}; _val=${_kv#*=}
             grep -q "^[a-z-]*|$_s|" "$CFG" || return 1
             awk -F'|' -v OFS='|' -v s="$_s" -v k="$_k" -v v="$_val" '$2 == s { f = 0; for (i = 3; i <= NF; i++) if (index($i, k "=") == 1) { $i = k "=" v; f = 1 } if (!f) $(NF + 1) = k "=" v } { print }' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG" ;;
        rename) _r=${2#nft-limiter.}; _o=${_r%%=*}; _n=${_r#*=}
             awk -F'|' -v OFS='|' -v o="$_o" -v n="$_n" '$2 == o { $2 = n } { print }' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG" ;;
        revert) : ;;
        show) : ;;
        export) [ ! -f "$CFG.broken" ] ;;
        *) echo "uci $*" >> "$LOG" ;;
    esac
}
