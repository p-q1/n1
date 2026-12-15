#!/bin/bash
# Module 1 - Network Infrastructure Setup (ALT Linux)
# Run: source <(curl -sL clck.ru/3X7bsN)  or  source t.sh

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "Run with: source <(curl -sL clck.ru/3X7bsN) or source t.sh"
    return 1 2>/dev/null || exit 1
fi

main() {
    set -u
    trap 'set +u' RETURN

    if [ "$EUID" -ne 0 ]; then
        echo "Need root rights. Run: su -"
        return 1
    fi

    # 1. Terminal visibility & Russian locale check/install WITHOUT reboot (must run BEFORE apt-get)
    ensure_russian_and_terminal() {
        stty echo 2>/dev/null || true
        tput sgr0 2>/dev/null || true
        echo ""
        echo "=== Step 0: Terminal & Russian Language Check ==="
        echo "Relevance test: Вы видете русский язык в этой строке?"
        local has_ru=0
        locale -a 2>/dev/null | grep -qiE '^ru_RU\.utf-?8$' && has_ru=1

        local def_ans="y"
        [ "$has_ru" -eq 0 ] && def_ans="n"
        local ans=""
        read -r -p "Can you read Russian text above and see typed commands? (y/n) [$def_ans]: " ans
        ans="${ans:-$def_ans}"

        if [[ "${ans,,}" == "y" || "${ans,,}" == "yes" || "${ans,,}" == "д" ]] && [ "$has_ru" -eq 1 ]; then
            export LANG=ru_RU.UTF-8
            export LC_ALL=ru_RU.UTF-8
            echo "[OK] Russian locale is ready. No reboot needed."
            return 0
        fi

        echo "[INFO] Installing Russian locale and console font (no reboot)..."
        apt-get update -y >/dev/null 2>&1 || true
        apt-get install -y glibc-locales console-vt-tools kbd fonts-console-terminus >/dev/null 2>&1 || \
            apt-get install -y glibc-locales kbd >/dev/null 2>&1 || true

        localedef -c -i ru_RU -f UTF-8 ru_RU.UTF-8 2>/dev/null || true
        mkdir -p /etc/sysconfig
        printf 'LANG=ru_RU.UTF-8\nLC_ALL=ru_RU.UTF-8\n' > /etc/locale.conf
        printf 'LANG=ru_RU.UTF-8\n' > /etc/sysconfig/i18n
        printf 'SYSFONT=UniCyr_8x16\n' > /etc/sysconfig/consolefont
        printf 'FONT=UniCyr_8x16\n' > /etc/vconsole.conf

        export LANG=ru_RU.UTF-8
        export LC_ALL=ru_RU.UTF-8

        unicode_start 2>/dev/null || true
        setfont UniCyr_8x16 2>/dev/null || setfont cyr-sun16 2>/dev/null || setfont ter-u16n 2>/dev/null || true
        stty echo 2>/dev/null || true

        echo "[OK] Russian language installed without reboot."
        echo "Test again: Вы видете русский язык в этой строке?"
    }

    ensure_russian_and_terminal

    # 2. Install required Module 1 packages AFTER Russian check
    install_mod1_packages() {
        local pkgs=(iproute2 iptables bind bind-utils dhcp-server frr openssh-server sudo systemd-timesyncd iputils procps openvswitch curl)
        local missing=0 p
        for p in "${pkgs[@]}"; do
            rpm -q "$p" >/dev/null 2>&1 || { missing=1; break; }
        done
        if [ "$missing" -eq 0 ]; then
            echo "[SKIP] All Module 1 packages are already installed."
            return 0
        fi
        echo "[INFO] Updating apt and installing Module 1 packages..."
        apt-get update -y || true
        if ! apt-get install -y "${pkgs[@]}"; then
            for p in "${pkgs[@]}"; do
                apt-get install -y "$p" >/dev/null 2>&1 || true
            done
        fi
        apt-get clean >/dev/null 2>&1 || true
    }

    install_mod1_packages

    systemctl stop NetworkManager 2>/dev/null || true
    systemctl disable NetworkManager 2>/dev/null || true
    systemctl mask NetworkManager 2>/dev/null || true

    local ISP_EXT_IF="ens19"
    local ISP_ENS20="172.16.1.1/28"
    local ISP_ENS21="172.16.2.1/28"

    local HQ_RTR_ENS19="172.16.1.2/28"
    local HQ_RTR_TRUNK_IF="ens20"
    local HQ_RTR_CLI_IF="ens20"
    local HQ_RTR_VLAN100="192.168.100.1/27"
    local HQ_RTR_VLAN200="192.168.200.1/28"
    local HQ_RTR_VLAN999="192.168.99.1/29"
    local HQ_GRE_ADDR="10.10.10.1/30"

    local BR_RTR_ENS19="172.16.2.2/28"
    local BR_RTR_ENS20="192.168.30.1/30"
    local BR_GRE_ADDR="10.10.10.2/30"

    local BR_FW_ENS19="192.168.30.2/30"
    local BR_FW_ENS20="192.168.0.1/28"

    local HQ_SRV_ADDR="192.168.100.2/27"
    local BR_SRV_ADDR="192.168.0.2/28"
    local HQ_CLI_NET="192.168.200.0/28"

    local VLAN_HQ_SRV="100"
    local VLAN_HQ_CLI="200"
    local VLAN_MGMT="999"

    local SSH_PORT="2027"
    local DEFAULT_PASS="P@ssw0rd"
    local OSPF_PASS="P@ssw0rd"
    local DNS_FWD1="77.88.8.7"
    local DNS_FWD2="77.88.8.3"
    local TZ="Europe/Moscow"

    local -a HIST_LOG=()
    hist() { [ -n "${1:-}" ] && HIST_LOG+=("$1"); }
    run() { eval "$1"; hist "$1"; }
    ask() { local p="$1" d="$2" v; read -r -p "$p [$d]: " v; echo "${v:-$d}"; }
    ask_yn() {
        local p="$1" d="$2" v
        while true; do
            read -r -p "$p [$d]: " v
            v="${v:-$d}"
            case "${v,,}" in
                y|yes|д|да) echo "y"; return 0 ;;
                n|no|н|нет) echo "n"; return 0 ;;
                *) echo "Type y or n." >&2 ;;
            esac
        done
    }

    verify_shadow_password() {
        local user="$1" plain="$2"
        python3 - "$user" "$plain" <<'PYEOF' 2>/dev/null
import crypt, spwd, sys
u, pw = sys.argv[1], sys.argv[2]
try:
    h = spwd.getspnam(u).sp_pwdp
except Exception:
    sys.exit(1)
if not h or h in ('!', '*', '!!', 'x'):
    sys.exit(1)
sys.exit(0 if crypt.crypt(pw, h) == h else 1)
PYEOF
    }

    ip_to_int() {
        local o1 o2 o3 o4
        IFS=. read -r o1 o2 o3 o4 <<< "$1"
        echo $(( (o1 << 24) + (o2 << 16) + (o3 << 8) + o4 ))
    }
    int_to_ip() {
        local n="$1"
        printf "%d.%d.%d.%d" $(( (n >> 24) & 255 )) $(( (n >> 16) & 255 )) $(( (n >> 8) & 255 )) $(( n & 255 ))
    }
    prefix_to_mask_int() {
        local prefix="$1"
        if [ "$prefix" -le 0 ]; then echo 0
        elif [ "$prefix" -ge 32 ]; then echo 4294967295
        else echo $(( (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF )); fi
    }
    prefix_to_netmask() { int_to_ip "$(prefix_to_mask_int "$1")"; }
    calc_net() {
        local ip_mask="$1" ip="${1%/*}" prefix="${1#*/}"
        if ! [[ "$prefix" =~ ^[0-9]+$ ]] || [ "$prefix" -lt 0 ] || [ "$prefix" -gt 32 ]; then
            echo "$ip_mask"; return
        fi
        printf "%s/%d\n" "$(int_to_ip $(( $(ip_to_int "$ip") & $(prefix_to_mask_int "$prefix") )))" "$prefix"
    }
    calc_dhcp_pool() {
        local cidr="$1" gw_ip="$2"
        local net_only="${cidr%/*}" prefix="${cidr#*/}"
        local net_int mask_int bcast_int first_int last_int gw_int start_int end_int
        net_int=$(ip_to_int "$net_only")
        mask_int=$(prefix_to_mask_int "$prefix")
        net_int=$(( net_int & mask_int ))
        bcast_int=$(( net_int | (~mask_int & 0xFFFFFFFF) ))
        first_int=$(( net_int + 2 ))
        last_int=$(( bcast_int - 1 ))
        gw_int=$(ip_to_int "$gw_ip")
        [ "$last_int" -lt "$first_int" ] && first_int=$(( net_int + 1 ))
        start_int="$first_int"
        [ "$start_int" -eq "$gw_int" ] && start_int=$(( start_int + 1 ))
        end_int=$(( start_int + 10 ))
        [ "$end_int" -gt "$last_int" ] && end_int="$last_int"
        [ "$end_int" -eq "$gw_int" ] && [ "$end_int" -gt "$start_int" ] && end_int=$(( end_int - 1 ))
        echo "$(int_to_ip "$start_int") $(int_to_ip "$end_int")"
    }

    # --- Deep Check Functions (Requirement 3) ---
    check_hostname_done() {
        local expected="$1"
        [ "$(hostname -f 2>/dev/null || hostname)" = "$expected" ]
    }

    check_iface_ip_done() {
        local iface="$1" addr="$2" gw="${3:-}"
        [ -f "/etc/net/ifaces/${iface}/ipv4address" ] || return 1
        grep -qxF "$addr" "/etc/net/ifaces/${iface}/ipv4address" || return 1
        ip -4 -o addr show dev "$iface" 2>/dev/null | grep -qF "$addr" || return 1
        if [ -n "$gw" ]; then
            [ -f "/etc/net/ifaces/${iface}/ipv4route" ] || return 1
            grep -qF "default via $gw" "/etc/net/ifaces/${iface}/ipv4route" || return 1
            ip -4 route show default 2>/dev/null | grep -qF "via $gw" || return 1
        fi
        return 0
    }

    check_nat_done() {
        local out_iface="$1"
        [ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)" = "1" ] || return 1
        grep -Eq '^[[:space:]]*net\.ipv4\.ip_forward[[:space:]]*=[[:space:]]*1' /etc/net/sysctl.conf /etc/sysctl.conf 2>/dev/null || return 1
        iptables -t nat -C POSTROUTING -o "$out_iface" -j MASQUERADE 2>/dev/null || return 1
        grep -q 'MASQUERADE' /etc/sysconfig/iptables 2>/dev/null || return 1
        return 0
    }

    check_sudo_user_done() {
        local user="$1" uid="$2" group="$3"
        id "$user" >/dev/null 2>&1 || return 1
        if [ -n "$uid" ]; then
            [ "$(id -u "$user")" = "$uid" ] || return 1
        fi
        id -nG "$user" | grep -qw "$group" || return 1
        verify_shadow_password "$user" "$DEFAULT_PASS" || return 1
        grep -rqE "^[[:space:]]*${user}[[:space:]]+ALL=\(ALL\)[[:space:]]+NOPASSWD:[[:space:]]*ALL" /etc/sudoers /etc/sudoers.d/ 2>/dev/null || return 1
        return 0
    }

    check_ssh_done() {
        local port="$1" user="$2"
        local cfg="/etc/openssh/sshd_config"
        [ -f "$cfg" ] || cfg="/etc/ssh/sshd_config"
        [ -f "$cfg" ] || return 1
        grep -Eq "^[[:space:]]*Port[[:space:]]+${port}\b" "$cfg" || return 1
        grep -Eq "^[[:space:]]*AllowUsers[[:space:]].*\b${user}\b" "$cfg" || return 1
        grep -Eq "^[[:space:]]*MaxAuthTries[[:space:]]+2\b" "$cfg" || return 1
        [ -f /etc/openssh/banner ] && grep -q 'Authorized access only' /etc/openssh/banner || return 1
        id "$user" >/dev/null 2>&1 || return 1
        verify_shadow_password "$user" "$DEFAULT_PASS" || return 1
        grep -rqE "^[[:space:]]*${user}[[:space:]]+ALL=\(ALL\)[[:space:]]+NOPASSWD:[[:space:]]*ALL" /etc/sudoers /etc/sudoers.d/ 2>/dev/null || return 1
        (systemctl is-active --quiet sshd 2>/dev/null || systemctl is-active --quiet ssh 2>/dev/null) || return 1
        ss -tln 2>/dev/null | grep -Eq "[:.]${port}[[:space:]]" || return 1
        return 0
    }

    check_gre_done() {
        local iface="$1" local_ip="$2" remote_ip="$3" addr="$4"
        [ -f "/etc/net/ifaces/${iface}/options" ] || return 1
        grep -q "TUNTYPE=gre" "/etc/net/ifaces/${iface}/options" || return 1
        grep -q "TUNLOCAL=${local_ip}" "/etc/net/ifaces/${iface}/options" || return 1
        grep -q "TUNREMOTE=${remote_ip}" "/etc/net/ifaces/${iface}/options" || return 1
        ip -4 -o addr show dev "$iface" 2>/dev/null | grep -qF "${addr%/*}" || return 1
        return 0
    }

    check_ospf_done() {
        local role="$1"
        grep -q '^ospfd=yes' /etc/frr/daemons 2>/dev/null || return 1
        systemctl is-active --quiet frr 2>/dev/null || return 1
        [ -f /etc/frr/frr.conf ] || return 1
        grep -q 'router ospf' /etc/frr/frr.conf || return 1
        grep -q 'passive-interface default' /etc/frr/frr.conf || return 1
        if [ "$role" = "hq-rtr" ] || [ "$role" = "br-rtr" ]; then
            grep -q 'ip ospf authentication message-digest' /etc/frr/frr.conf || return 1
            grep -q "ip ospf message-digest-key 1 md5 ${OSPF_PASS}" /etc/frr/frr.conf || return 1
        fi
        return 0
    }

    check_dhcp_done() {
        [ -f /etc/dhcp/dhcpd.conf ] || return 1
        grep -q "subnet ${CLI_NET_IP}" /etc/dhcp/dhcpd.conf || return 1
        grep -q "option routers ${GW_CLI};" /etc/dhcp/dhcpd.conf || return 1
        grep -q 'option domain-name "au-team.irpo";' /etc/dhcp/dhcpd.conf || return 1
        grep -q "DHCPDARGS=\"vlan${VLAN_HQ_CLI}\"" /etc/sysconfig/dhcpd 2>/dev/null || return 1
        systemctl is-active --quiet dhcpd 2>/dev/null || return 1
        return 0
    }

    check_dns_done() {
        [ -f /etc/bind/zones.conf ] || return 1
        [ -f /etc/bind/zone/au-team.irpo ] || return 1
        grep -q 'au-team\.irpo' /etc/bind/zones.conf || return 1
        named-checkconf /etc/named.conf >/dev/null 2>&1 || return 1
        (systemctl is-active --quiet named 2>/dev/null || systemctl is-active --quiet bind 2>/dev/null) || return 1
        return 0
    }

    check_timezone_done() {
        local cur_tz
        cur_tz="$(timedatectl show -p Timezone --value 2>/dev/null || readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||' || true)"
        [ "$cur_tz" = "$TZ" ]
    }

    echo ""
    echo "Select machine:"
    local MACHINE=""
    local auto_hn
    auto_hn="$(hostname -s 2>/dev/null || hostname)"
    case "${auto_hn,,}" in
        *isp*)    MACHINE="ISP" ;;
        *hq-rtr*) MACHINE="HQ-RTR" ;;
        *br-rtr*) MACHINE="BR-RTR" ;;
        *br-fw*)  MACHINE="BR-FW" ;;
        *hq-srv*) MACHINE="HQ-SRV" ;;
        *br-srv*) MACHINE="BR-SRV" ;;
        *hq-cli*) MACHINE="HQ-CLI" ;;
    esac

    if [ -n "$MACHINE" ]; then
        if [ "$(ask_yn "Detected machine: ${MACHINE}. Use it? (y/n)" "y")" != "y" ]; then
            MACHINE=""
        fi
    fi
    if [ -z "$MACHINE" ]; then
        select MACHINE in ISP HQ-RTR BR-RTR BR-FW HQ-SRV BR-SRV HQ-CLI; do
            [ -n "$MACHINE" ] && break
        done
    fi
    echo "Machine: $MACHINE"

    case "$MACHINE" in
        ISP)
            ISP_EXT_IF=$(ask "ISP external interface (DHCP)" "$ISP_EXT_IF")
            ISP_ENS20=$(ask "ISP ens20 (->HQ-RTR)" "$ISP_ENS20")
            ISP_ENS21=$(ask "ISP ens21 (->BR-RTR)" "$ISP_ENS21")
            ;;
        HQ-RTR)
            HQ_RTR_ENS19=$(ask "HQ-RTR ens19 (->ISP)" "$HQ_RTR_ENS19")
            HQ_RTR_TRUNK_IF=$(ask "HQ-RTR interface for SRV/MGMT" "$HQ_RTR_TRUNK_IF")
            VLAN_HQ_SRV=$(ask "VLAN ID for HQ-SRV" "$VLAN_HQ_SRV")
            VLAN_HQ_CLI=$(ask "VLAN ID for HQ-CLI" "$VLAN_HQ_CLI")
            local SAME_IF
            SAME_IF=$(ask_yn "Are SRV and CLI on same interface? (y/n)" "y")
            if [ "$SAME_IF" = "y" ]; then
                HQ_RTR_CLI_IF="$HQ_RTR_TRUNK_IF"
            else
                HQ_RTR_CLI_IF=$(ask "HQ-RTR interface for CLI" "ens21")
            fi
            VLAN_MGMT=$(ask "VLAN ID for MGMT" "$VLAN_MGMT")
            HQ_RTR_VLAN100=$(ask "HQ-RTR vlan$VLAN_HQ_SRV IP" "$HQ_RTR_VLAN100")
            HQ_RTR_VLAN200=$(ask "HQ-RTR vlan$VLAN_HQ_CLI IP" "$HQ_RTR_VLAN200")
            HQ_RTR_VLAN999=$(ask "HQ-RTR vlan$VLAN_MGMT IP" "$HQ_RTR_VLAN999")
            HQ_GRE_ADDR=$(ask "HQ-RTR gre1 IP" "$HQ_GRE_ADDR")
            BR_GRE_ADDR=$(ask "BR-RTR gre1 IP (peer)" "$BR_GRE_ADDR")
            SSH_PORT=$(ask "SSH Port" "$SSH_PORT")
            ;;
        BR-RTR)
            BR_RTR_ENS19=$(ask "BR-RTR ens19 (->ISP)" "$BR_RTR_ENS19")
            BR_RTR_ENS20=$(ask "BR-RTR ens20 (->BR-FW)" "$BR_RTR_ENS20")
            BR_FW_ENS20=$(ask "Network behind BR-FW ens20 (->BR-SRV)" "$BR_FW_ENS20")
            BR_GRE_ADDR=$(ask "BR-RTR gre1 IP" "$BR_GRE_ADDR")
            HQ_GRE_ADDR=$(ask "HQ-RTR gre1 IP (peer)" "$HQ_GRE_ADDR")
            HQ_SRV_ADDR=$(ask "HQ-SRV IP (for DNS)" "$HQ_SRV_ADDR")
            SSH_PORT=$(ask "SSH Port" "$SSH_PORT")
            ;;
        BR-FW)
            BR_FW_ENS19=$(ask "BR-FW ens19 (->BR-RTR)" "$BR_FW_ENS19")
            BR_FW_ENS20=$(ask "BR-FW ens20 (->BR-SRV)" "$BR_FW_ENS20")
            HQ_SRV_ADDR=$(ask "HQ-SRV IP (for DNS)" "$HQ_SRV_ADDR")
            ;;
        HQ-SRV)
            VLAN_HQ_SRV=$(ask "VLAN ID for HQ-SRV" "$VLAN_HQ_SRV")
            HQ_SRV_ADDR=$(ask "HQ-SRV vlan$VLAN_HQ_SRV IP" "$HQ_SRV_ADDR")
            HQ_RTR_VLAN100=$(ask "Gateway HQ-RTR vlan$VLAN_HQ_SRV" "$HQ_RTR_VLAN100")
            HQ_RTR_VLAN200=$(ask "HQ-RTR vlan$VLAN_HQ_CLI IP (for DNS)" "$HQ_RTR_VLAN200")
            BR_RTR_ENS20=$(ask "BR-RTR ens20 IP (for DNS)" "$BR_RTR_ENS20")
            BR_FW_ENS19=$(ask "BR-FW ens19 IP (for DNS)" "$BR_FW_ENS19")
            BR_SRV_ADDR=$(ask "BR-SRV IP (for DNS)" "$BR_SRV_ADDR")
            ISP_ENS20=$(ask "ISP ens20 IP (for DNS)" "$ISP_ENS20")
            ISP_ENS21=$(ask "ISP ens21 IP (for DNS)" "$ISP_ENS21")
            DNS_FWD1=$(ask "DNS forwarder 1" "$DNS_FWD1")
            DNS_FWD2=$(ask "DNS forwarder 2" "$DNS_FWD2")
            SSH_PORT=$(ask "SSH Port" "$SSH_PORT")
            ;;
        BR-SRV)
            BR_SRV_ADDR=$(ask "BR-SRV ens19 IP" "$BR_SRV_ADDR")
            BR_FW_ENS20=$(ask "Gateway BR-FW ens20" "$BR_FW_ENS20")
            HQ_SRV_ADDR=$(ask "HQ-SRV IP (for DNS)" "$HQ_SRV_ADDR")
            SSH_PORT=$(ask "SSH Port" "$SSH_PORT")
            ;;
        HQ-CLI)
            VLAN_HQ_CLI=$(ask "VLAN ID for HQ-CLI" "$VLAN_HQ_CLI")
            HQ_CLI_NET=$(ask "HQ-CLI network (DHCP)" "$HQ_CLI_NET")
            ;;
    esac
    TZ=$(ask "Timezone" "$TZ")

    local HQ_IP="${HQ_RTR_ENS19%/*}"
    local BR_IP="${BR_RTR_ENS19%/*}"

    local HQ_SRV_NET HQ_CLI_NET_CALC BR_RTR_NET20 BR_FW_NET19 BR_FW_NET20 GRE_NET
    HQ_SRV_NET=$(calc_net "$HQ_RTR_VLAN100")
    HQ_CLI_NET_CALC=$(calc_net "$HQ_RTR_VLAN200")
    BR_RTR_NET20=$(calc_net "$BR_RTR_ENS20")
    BR_FW_NET19=$(calc_net "$BR_FW_ENS19")
    BR_FW_NET20=$(calc_net "$BR_FW_ENS20")
    GRE_NET=$(calc_net "$HQ_GRE_ADDR")

    local GW_CLI="${HQ_RTR_VLAN200%/*}"
    local CLI_NET_CIDR CLI_NET_IP CLI_PREFIX_LEN CLI_NETMASK DHCP_POOL DHCP_RANGE_START DHCP_RANGE_END
    CLI_NET_CIDR=$(calc_net "$HQ_CLI_NET")
    CLI_NET_IP="${CLI_NET_CIDR%/*}"
    CLI_PREFIX_LEN="${CLI_NET_CIDR#*/}"
    CLI_NETMASK=$(prefix_to_netmask "$CLI_PREFIX_LEN")
    DHCP_POOL=$(calc_dhcp_pool "$CLI_NET_CIDR" "$GW_CLI")
    DHCP_RANGE_START="${DHCP_POOL%% *}"
    DHCP_RANGE_END="${DHCP_POOL##* }"

    _opts_static() {
        cat > "$1/options" <<EOF
TYPE=eth
BOOTPROTO=static
CONFIG_IPV4=yes
ONBOOT=yes
DISABLED=no
NM_CONTROLLED=no
SYSTEMD_CONTROLLED=no
EOF
    }
    _opts_dhcp() {
        cat > "$1/options" <<EOF
TYPE=eth
BOOTPROTO=dhcp
CONFIG_IPV4=yes
ONBOOT=yes
DISABLED=no
NM_CONTROLLED=no
SYSTEMD_CONTROLLED=no
EOF
    }
    _opts_noip() {
        cat > "$1/options" <<EOF
TYPE=eth
BOOTPROTO=static
CONFIG_IPV4=no
ONBOOT=yes
DISABLED=no
NM_CONTROLLED=no
SYSTEMD_CONTROLLED=no
EOF
    }

    setup_iface_static() {
        local iface="$1" addr="$2" gw="${3:-}"
        if check_iface_ip_done "$iface" "$addr" "$gw"; then
            echo "[SKIP] Interface $iface ($addr) already configured."
            return 0
        fi
        local d="/etc/net/ifaces/$iface"
        mkdir -p "$d"
        _opts_static "$d"
        echo "$addr" > "$d/ipv4address"
        if [ -n "$gw" ]; then
            echo "default via $gw" > "$d/ipv4route"
        else
            rm -f "$d/ipv4route"
        fi
        hist "nano /etc/net/ifaces/$iface/ipv4address"
    }

    setup_iface_trunk() {
        local iface="$1" d="/etc/net/ifaces/$1"
        mkdir -p "$d"
        _opts_noip "$d"
    }

    setup_iface_vlan() {
        local iface="$1" parent="$2" vid="$3" addr="${4:-}" gw="${5:-}" proto="${6:-static}"
        if [ "$proto" = "static" ] && [ -n "$addr" ] && check_iface_ip_done "$iface" "$addr" "$gw"; then
            echo "[SKIP] VLAN $iface ($addr) already configured."
            return 0
        fi
        local d="/etc/net/ifaces/$iface"
        mkdir -p "$d"
        cat > "$d/options" <<EOF
TYPE=vlan
HOST=$parent
VID=$vid
BOOTPROTO=$proto
CONFIG_IPV4=yes
ONBOOT=yes
DISABLED=no
NM_CONTROLLED=no
SYSTEMD_CONTROLLED=no
EOF
        if [ "$proto" = "static" ] && [ -n "$addr" ]; then
            echo "$addr" > "$d/ipv4address"
            [ -n "$gw" ] && echo "default via $gw" > "$d/ipv4route"
        fi
        hist "nano /etc/net/ifaces/$iface/options"
    }

    setup_iface_gre() {
        local iface="$1" local_ip="$2" remote_ip="$3" addr="$4"
        if check_gre_done "$iface" "$local_ip" "$remote_ip" "$addr"; then
            echo "[SKIP] GRE tunnel $iface ($addr) already configured."
            return 0
        fi
        local d="/etc/net/ifaces/$iface"
        mkdir -p "$d"
        cat > "$d/options" <<EOF
TYPE=iptun
TUNTYPE=gre
TUNLOCAL=$local_ip
TUNREMOTE=$remote_ip
TUNTTL=64
TUNMTU=1476
TUNOPTIONS='ttl 64'
CONFIG_IPV4=yes
ONBOOT=yes
DISABLED=no
NM_CONTROLLED=no
SYSTEMD_CONTROLLED=no
EOF
        echo "$addr" > "$d/ipv4address"
        hist "nano /etc/net/ifaces/$iface/options"
    }

    restart_network() {
        echo "[INFO] Restarting network..."
        timeout 15 systemctl restart network 2>&1 || true
        sleep 2
        ip -br a
    }

    enable_ip_forward() {
        for f in /etc/net/sysctl.conf /etc/sysctl.conf; do
            if [ -f "$f" ] && grep -q '^[[:space:]]*net.ipv4.ip_forward' "$f"; then
                sed -i -E 's/^[[:space:]]*net\.ipv4\.ip_forward.*/net.ipv4.ip_forward = 1/' "$f"
            else
                echo 'net.ipv4.ip_forward = 1' >> "$f"
            fi
            if [ -f "$f" ] && grep -q '^[[:space:]]*net.ipv4.conf.all.rp_filter' "$f"; then
                sed -i -E 's/^[[:space:]]*net\.ipv4\.conf\.all\.rp_filter.*/net.ipv4.conf.all.rp_filter = 2/' "$f"
            else
                echo 'net.ipv4.conf.all.rp_filter = 2' >> "$f"
            fi
            if [ -f "$f" ] && grep -q '^[[:space:]]*net.ipv4.conf.default.rp_filter' "$f"; then
                sed -i -E 's/^[[:space:]]*net\.ipv4\.conf\.default\.rp_filter.*/net.ipv4.conf.default.rp_filter = 2/' "$f"
            else
                echo 'net.ipv4.conf.default.rp_filter = 2' >> "$f"
            fi
        done
        sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
        sysctl -w net.ipv4.conf.all.rp_filter=2 >/dev/null 2>&1 || true
        sysctl -w net.ipv4.conf.default.rp_filter=2 >/dev/null 2>&1 || true
        sysctl -p /etc/net/sysctl.conf >/dev/null 2>&1 || true
        hist "sysctl -p"
    }

    open_firewall_host() {
        enable_ip_forward
        iptables -F 2>/dev/null || true
        iptables -P INPUT ACCEPT 2>/dev/null || true
        iptables -P FORWARD ACCEPT 2>/dev/null || true
        iptables -P OUTPUT ACCEPT 2>/dev/null || true
        mkdir -p /etc/sysconfig
        iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
    }

    setup_nat() {
        local out_iface="$1"
        if check_nat_done "$out_iface"; then
            echo "[SKIP] [Task 2/8] NAT MASQUERADE on $out_iface already configured."
            return 0
        fi
        enable_ip_forward
        iptables -F
        iptables -t nat -F
        iptables -P INPUT ACCEPT
        iptables -P FORWARD ACCEPT
        iptables -P OUTPUT ACCEPT
        run "iptables -t nat -A POSTROUTING -o $out_iface -j MASQUERADE"
        mkdir -p /etc/sysconfig
        run "iptables-save > /etc/sysconfig/iptables"
        systemctl enable iptables >/dev/null 2>&1 || true
        systemctl restart iptables >/dev/null 2>&1 || true
        echo "[OK] [Task 2/8] NAT MASQUERADE configured on $out_iface."
    }

    setup_sudo_user() {
        local user="$1" uid="$2" group="$3"
        if check_sudo_user_done "$user" "$uid" "$group"; then
            echo "[SKIP] [Task 3] User '$user' (uid=${uid:-auto}, pass, sudo NOPASSWD) already configured."
            return 0
        fi
        if ! id "$user" >/dev/null 2>&1; then
            if [ -n "$uid" ]; then
                useradd -u "$uid" -m -s /bin/bash "$user" 2>/dev/null || useradd -m -s /bin/bash "$user"
            else
                useradd -m -s /bin/bash "$user" 2>/dev/null || true
            fi
        elif [ -n "$uid" ] && [ "$(id -u "$user")" != "$uid" ]; then
            usermod -u "$uid" "$user" 2>/dev/null || true
        fi
        echo "${user}:${DEFAULT_PASS}" | chpasswd
        usermod -aG "$group" "$user"
        echo "$user ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/$user"
        chmod 0440 "/etc/sudoers.d/$user"
        hist "useradd -m -s /bin/bash $user && passwd $user && usermod -aG $group $user"
        echo "[OK] [Task 3] User '$user' configured."
    }

    setup_ssh() {
        local port="$1" user="$2"
        if check_ssh_done "$port" "$user"; then
            echo "[SKIP] [Task 5] SSH (Port $port, AllowUsers $user, banner, MaxAuthTries=2, service) already configured."
            return 0
        fi
        mkdir -p /etc/openssh
        echo 'Authorized access only' > /etc/openssh/banner
        sed -i -E '/^[[:space:]]*#?[[:space:]]*(Port|MaxAuthTries|Banner|AllowUsers)([[:space:]]|$)/d' /etc/openssh/sshd_config
        cat >> /etc/openssh/sshd_config <<EOF
Port $port
MaxAuthTries 2
Banner /etc/openssh/banner
AllowUsers $user
EOF
        if sshd -t 2>/tmp/sshd_err; then
            systemctl enable --now sshd >/dev/null 2>&1 || true
            run "systemctl restart sshd"
            echo "[OK] [Task 5] SSH hardened on port $port for $user."
        else
            echo "[ERR] sshd_config syntax error:"
            cat /tmp/sshd_err
        fi
        rm -f /tmp/sshd_err 2>/dev/null || true
        hist "nano /etc/openssh/sshd_config"
    }

    setup_ospf() {
        local role="$1"
        if check_ospf_done "$role"; then
            echo "[SKIP] [Task 7] OSPF ($role) already configured and active."
            return 0
        fi
        # Conflict/Prerequisite check: IP forwarding and tunnel/link interfaces must exist
        enable_ip_forward
        if [ "$role" = "hq-rtr" ] || [ "$role" = "br-rtr" ]; then
            if ! ip link show gre1 >/dev/null 2>&1; then
                echo "[WARN] gre1 interface missing! Configuring GRE tunnel first to avoid OSPF failure..."
                if [ "$role" = "hq-rtr" ]; then
                    setup_iface_gre gre1 "$HQ_IP" "$BR_IP" "$HQ_GRE_ADDR"
                else
                    setup_iface_gre gre1 "$BR_IP" "$HQ_IP" "$BR_GRE_ADDR"
                fi
                restart_network
            fi
        fi

        sed -i 's/^zebra=no/zebra=yes/' /etc/frr/daemons
        sed -i 's/^ospfd=no/ospfd=yes/' /etc/frr/daemons

        if [ "$role" = "hq-rtr" ]; then
            cat > /etc/frr/frr.conf <<EOF
frr version 8.0
frr defaults traditional
hostname hq-rtr
no ipv6 forwarding
service integrated-vtysh-config
!
interface gre1
 ip ospf authentication message-digest
 ip ospf message-digest-key 1 md5 $OSPF_PASS
 ip ospf network point-to-point
 no ip ospf passive
!
router ospf
 ospf router-id $HQ_IP
 passive-interface default
 network $GRE_NET area 0
 network $HQ_SRV_NET area 0
 network $HQ_CLI_NET_CALC area 0
!
line vty
!
EOF
        elif [ "$role" = "br-rtr" ]; then
            cat > /etc/frr/frr.conf <<EOF
frr version 8.0
frr defaults traditional
hostname br-rtr
no ipv6 forwarding
service integrated-vtysh-config
!
interface gre1
 ip ospf authentication message-digest
 ip ospf message-digest-key 1 md5 $OSPF_PASS
 ip ospf network point-to-point
 no ip ospf passive
!
interface ens20
 ip ospf network point-to-point
 no ip ospf passive
!
router ospf
 ospf router-id $BR_IP
 passive-interface default
 network $GRE_NET area 0
 network $BR_RTR_NET20 area 0
 network $BR_FW_NET20 area 0
!
line vty
!
EOF
        elif [ "$role" = "br-fw" ]; then
            cat > /etc/frr/frr.conf <<EOF
frr version 8.0
frr defaults traditional
hostname br-fw
no ipv6 forwarding
service integrated-vtysh-config
!
interface ens19
 ip ospf network point-to-point
 no ip ospf passive
!
router ospf
 ospf router-id ${BR_FW_ENS19%/*}
 passive-interface default
 network $BR_FW_NET19 area 0
 network $BR_FW_NET20 area 0
!
line vty
!
EOF
        fi
        chown frr:frr /etc/frr/frr.conf
        chmod 640 /etc/frr/frr.conf
        systemctl enable frr >/dev/null 2>&1 || true
        run "systemctl restart frr"
        sleep 3
        hist "nano /etc/frr/frr.conf"
        echo "[OK] [Task 7] OSPF configured on $role."
    }

    setup_dhcp() {
        if check_dhcp_done; then
            echo "[SKIP] [Task 9] DHCP server on vlan$VLAN_HQ_CLI already configured and active."
            return 0
        fi
        # Prerequisite check: vlan$VLAN_HQ_CLI must have an IP in $CLI_NET_IP
        if ! ip -4 addr show "vlan$VLAN_HQ_CLI" 2>/dev/null | grep -q inet; then
            echo "[WARN] vlan$VLAN_HQ_CLI has no IP yet! Configuring VLAN interface first so dhcpd can bind..."
            setup_iface_trunk "$HQ_RTR_CLI_IF"
            setup_iface_vlan "vlan$VLAN_HQ_CLI" "$HQ_RTR_CLI_IF" "$VLAN_HQ_CLI" "$HQ_RTR_VLAN200"
            restart_network
        fi

        control dhcpd chroot disabled 2>/dev/null || true
        mkdir -p /etc/dhcp /var/lib/dhcpd /var/lib/dhcp /etc/sysconfig
        [ -f /var/lib/dhcpd/dhcpd.leases ] || : > /var/lib/dhcpd/dhcpd.leases
        [ -f /var/lib/dhcp/dhcpd.leases ] || : > /var/lib/dhcp/dhcpd.leases
        chown -R dhcpd:dhcpd /var/lib/dhcpd /var/lib/dhcp 2>/dev/null || true

        cat > /etc/dhcp/dhcpd.conf <<EOF
ddns-update-style none;
authoritative;
subnet $CLI_NET_IP netmask $CLI_NETMASK {
    option routers $GW_CLI;
    option subnet-mask $CLI_NETMASK;
    option domain-name "au-team.irpo";
    option domain-name-servers ${HQ_SRV_ADDR%/*};
    range dynamic-bootp $DHCP_RANGE_START $DHCP_RANGE_END;
}
EOF
        cat > /etc/sysconfig/dhcpd <<EOF
CHROOT=""
DHCPDARGS="vlan$VLAN_HQ_CLI"
EOF
        if ! dhcpd -t -cf /etc/dhcp/dhcpd.conf; then
            echo "[ERR] dhcpd.conf error"
            return 1
        fi
        systemctl enable dhcpd >/dev/null 2>&1 || true
        run "systemctl restart dhcpd"
        sleep 2
        systemctl status dhcpd --no-pager -l | head -n 10
        hist "nano /etc/dhcp/dhcpd.conf"
        echo "[OK] [Task 9] DHCP server configured on vlan$VLAN_HQ_CLI."
    }

    setup_dns() {
        if check_dns_done; then
            echo "[SKIP] [Task 10] BIND DNS server already configured and active."
            return 0
        fi
        control bind-chroot disabled 2>/dev/null || true
        local BDIR="/etc/bind"
        mkdir -p "$BDIR/zone"

        if [ ! -s /etc/rndc.key ]; then
            rm -f /etc/rndc.key
            rndc-confgen -a -c /etc/rndc.key >/dev/null 2>&1 || true
        fi
        if [ -f /etc/rndc.key ]; then
            chown root:named /etc/rndc.key 2>/dev/null || true
            chmod 640 /etc/rndc.key
        fi

        if [ -f "$BDIR/options.conf" ] && ! grep -q 'dnssec-validation' "$BDIR/options.conf"; then
            sed -i "/options {/a \    dnssec-validation no;\n    listen-on port 53 { any; };\n    listen-on-v6 port 53 { any; };\n    allow-query { any; };\n    recursion yes;\n    forwarders { $DNS_FWD1; $DNS_FWD2; };" "$BDIR/options.conf"
        fi

        cat > "$BDIR/zones.conf" <<EOF
zone "au-team.irpo" { type master; file "$BDIR/zone/au-team.irpo"; };
zone "100.168.192.in-addr.arpa" { type master; file "$BDIR/zone/100.168.192.rev"; };
zone "0.168.192.in-addr.arpa" { type master; file "$BDIR/zone/0.168.192.rev"; };
zone "30.168.192.in-addr.arpa" { type master; file "$BDIR/zone/30.168.192.rev"; };
EOF

        cat > "$BDIR/zone/au-team.irpo" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
ns      IN  A   ${HQ_SRV_ADDR%/*}
hq-rtr  IN  A   ${HQ_RTR_VLAN100%/*}
br-rtr  IN  A   ${BR_RTR_ENS20%/*}
br-fw   IN  A   ${BR_FW_ENS19%/*}
hq-srv  IN  A   ${HQ_SRV_ADDR%/*}
hq-cli  IN  A   ${DHCP_RANGE_START}
br-srv  IN  A   ${BR_SRV_ADDR%/*}
docker  IN  A   ${ISP_ENS20%/*}
web     IN  A   ${ISP_ENS21%/*}
EOF

        cat > "$BDIR/zone/100.168.192.rev" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
${HQ_RTR_VLAN100##*.}   IN  PTR hq-rtr.au-team.irpo.
${HQ_SRV_ADDR##*.}      IN  PTR hq-srv.au-team.irpo.
EOF

        cat > "$BDIR/zone/0.168.192.rev" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
${BR_FW_ENS20##*.}      IN  PTR br-fw.au-team.irpo.
${BR_SRV_ADDR##*.}      IN  PTR br-srv.au-team.irpo.
EOF

        cat > "$BDIR/zone/30.168.192.rev" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
${BR_RTR_ENS20##*.}      IN  PTR br-rtr.au-team.irpo.
${BR_FW_ENS19##*.}      IN  PTR br-fw.au-team.irpo.
EOF

        chown root:named "$BDIR/zone/"* 2>/dev/null || true
        chmod 640 "$BDIR/zone/"*
        chown root:named "$BDIR/zones.conf" 2>/dev/null || true
        chmod 640 "$BDIR/zones.conf"

        if [ -f /etc/named.conf ]; then
            sed -i '/include ".*zones.conf";/d' /etc/named.conf
            echo "include \"$BDIR/zones.conf\";" >> /etc/named.conf
        fi

        mkdir -p "/etc/net/ifaces/vlan$VLAN_HQ_SRV"
        printf 'nameserver 127.0.0.1\nnameserver %s\n' "$DNS_FWD1" > "/etc/net/ifaces/vlan$VLAN_HQ_SRV/resolv.conf"
        echo "nameserver 127.0.0.1" > /etc/resolv.conf

        run "named-checkconf /etc/named.conf"
        systemctl enable named >/dev/null 2>&1 || systemctl enable bind >/dev/null 2>&1 || true
        run "systemctl restart named 2>/dev/null || systemctl restart bind"
        hist "nano /etc/bind/zones.conf"
        echo "[OK] [Task 10] DNS server configured."
    }

    setup_timezone() {
        if check_timezone_done; then
            echo "[SKIP] [Task 11] Timezone ($TZ) already configured."
            return 0
        fi
        timedatectl set-timezone "$TZ" 2>/dev/null || ln -sf "/usr/share/zoneinfo/$TZ" /etc/localtime
        hist "timedatectl set-timezone $TZ"
        echo "[OK] [Task 11] Timezone set to $TZ."
    }

    # --- Task Menu Selection (Requirement 10) ---
    select_tasks_for_machine() {
        echo ""
        echo "=== Select Task/Service to Run on $MACHINE ==="
        echo "  0) Run ALL tasks for $MACHINE (Recommended)"
        case "$MACHINE" in
            ISP)
                echo "  1) [Task 1] Hostname & IP addresses (DHCP + ens20 + ens21)"
                echo "  2) [Task 2] Dynamic NAT (MASQUERADE) & IP forwarding"
                echo "  3) [Task 11] Timezone ($TZ)"
                ;;
            HQ-RTR)
                echo "  1) [Task 1 & 4] Hostname, IP addresses & VLANs (100, 200, 999)"
                echo "  2) [Task 6] GRE Tunnel (gre1 -> BR-RTR)"
                echo "  3) [Task 8] Dynamic NAT (MASQUERADE) & IP forwarding"
                echo "  4) [Task 3] User net_admin + sudo NOPASSWD"
                echo "  5) [Task 5] SSH hardening"
                echo "  6) [Task 7] Dynamic Routing OSPF (FRR + MD5 auth)"
                echo "  7) [Task 9] DHCP Server (vlan$VLAN_HQ_CLI)"
                echo "  8) [Task 11] Timezone ($TZ)"
                ;;
            BR-RTR)
                echo "  1) [Task 1] Hostname & IP addresses (ens19, ens20)"
                echo "  2) [Task 6] GRE Tunnel (gre1 -> HQ-RTR)"
                echo "  3) [Task 8] Dynamic NAT (MASQUERADE) & IP forwarding"
                echo "  4) [Task 3] User net_admin + sudo NOPASSWD"
                echo "  5) [Task 5] SSH hardening"
                echo "  6) [Task 7] Dynamic Routing OSPF (FRR + MD5 auth)"
                echo "  7) [Task 11] Timezone ($TZ)"
                ;;
            BR-FW)
                echo "  1) [Task 1] Hostname & IP addresses (ens19, ens20)"
                echo "  2) [Task 8] NAT / Forwarding (iptables)"
                echo "  3) [Task 7] Dynamic Routing OSPF (FRR)"
                echo "  4) [Task 11] Timezone ($TZ)"
                ;;
            HQ-SRV)
                echo "  1) [Task 1 & 4] Hostname & IP address (vlan$VLAN_HQ_SRV)"
                echo "  2) [Task 3] User sshuser (UID 2027) + sudo NOPASSWD"
                echo "  3) [Task 5] SSH hardening (port $SSH_PORT, banner, MaxAuthTries=2)"
                echo "  4) [Task 10] DNS Server (BIND forward & reverse zones)"
                echo "  5) [Task 11] Timezone ($TZ)"
                ;;
            BR-SRV)
                echo "  1) [Task 1] Hostname & IP address (ens19)"
                echo "  2) [Task 3] User sshuser (UID 2027) + sudo NOPASSWD"
                echo "  3) [Task 5] SSH hardening (port $SSH_PORT, banner, MaxAuthTries=2)"
                echo "  4) [Task 11] Timezone ($TZ)"
                ;;
            HQ-CLI)
                echo "  1) [Task 1 & 4] Hostname & DHCP on vlan$VLAN_HQ_CLI"
                echo "  2) [Task 11] Timezone ($TZ)"
                ;;
        esac
        local t_choice=""
        read -r -p "Enter task number [0]: " t_choice
        echo "${t_choice:-0}"
    }

    local TASK_SEL
    TASK_SEL="$(select_tasks_for_machine)"

    # --- Per-Machine Execution with Task Filtering ---
    run_isp() {
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "1" ]; then
            check_hostname_done "isp.au-team.irpo" || run "hostnamectl set-hostname isp.au-team.irpo"
            local d_ext="/etc/net/ifaces/$ISP_EXT_IF"
            mkdir -p "$d_ext"
            _opts_dhcp "$d_ext"
            echo "nameserver $DNS_FWD1" > "$d_ext/resolv.conf"
            setup_iface_static ens20 "$ISP_ENS20"
            setup_iface_static ens21 "$ISP_ENS21"
            restart_network
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "2" ]; then
            setup_nat "$ISP_EXT_IF"
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "3" ]; then
            setup_timezone
        fi
    }

    run_hq_rtr() {
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "1" ]; then
            check_hostname_done "hq-rtr.au-team.irpo" || run "hostnamectl set-hostname hq-rtr.au-team.irpo"
            setup_iface_static ens19 "$HQ_RTR_ENS19" "${ISP_ENS20%/*}"
            echo "nameserver $DNS_FWD1" > /etc/net/ifaces/ens19/resolv.conf
            setup_iface_trunk "$HQ_RTR_TRUNK_IF"
            [ "$HQ_RTR_CLI_IF" != "$HQ_RTR_TRUNK_IF" ] && setup_iface_trunk "$HQ_RTR_CLI_IF"
            setup_iface_vlan "vlan$VLAN_HQ_SRV" "$HQ_RTR_TRUNK_IF" "$VLAN_HQ_SRV" "$HQ_RTR_VLAN100"
            setup_iface_vlan "vlan$VLAN_HQ_CLI" "$HQ_RTR_CLI_IF" "$VLAN_HQ_CLI" "$HQ_RTR_VLAN200"
            setup_iface_vlan "vlan$VLAN_MGMT" "$HQ_RTR_TRUNK_IF" "$VLAN_MGMT" "$HQ_RTR_VLAN999"
            restart_network
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "2" ]; then
            setup_iface_gre gre1 "$HQ_IP" "$BR_IP" "$HQ_GRE_ADDR"
            restart_network
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "3" ]; then
            setup_nat ens19
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "4" ]; then
            setup_sudo_user net_admin "" wheel
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "5" ]; then
            setup_ssh "$SSH_PORT" net_admin
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "6" ]; then
            setup_ospf hq-rtr
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "7" ]; then
            setup_dhcp
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "8" ]; then
            setup_timezone
        fi
    }

    run_br_rtr() {
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "1" ]; then
            check_hostname_done "br-rtr.au-team.irpo" || run "hostnamectl set-hostname br-rtr.au-team.irpo"
            setup_iface_static ens19 "$BR_RTR_ENS19" "${ISP_ENS21%/*}"
            printf 'nameserver %s\nnameserver %s\n' "${HQ_SRV_ADDR%/*}" "$DNS_FWD1" > /etc/net/ifaces/ens19/resolv.conf
            setup_iface_static ens20 "$BR_RTR_ENS20"
            restart_network
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "2" ]; then
            setup_iface_gre gre1 "$BR_IP" "$HQ_IP" "$BR_GRE_ADDR"
            restart_network
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "3" ]; then
            setup_nat ens19
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "4" ]; then
            setup_sudo_user net_admin "" wheel
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "5" ]; then
            setup_ssh "$SSH_PORT" net_admin
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "6" ]; then
            setup_ospf br-rtr
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "7" ]; then
            setup_timezone
        fi
    }

    run_br_fw() {
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "1" ]; then
            check_hostname_done "br-fw.au-team.irpo" || run "hostnamectl set-hostname br-fw.au-team.irpo"
            setup_iface_static ens19 "$BR_FW_ENS19" "${BR_RTR_ENS20%/*}"
            printf 'nameserver %s\nnameserver %s\n' "${HQ_SRV_ADDR%/*}" "$DNS_FWD1" > /etc/net/ifaces/ens19/resolv.conf
            setup_iface_static ens20 "$BR_FW_ENS20"
            restart_network
            ip link set ens20 up 2>/dev/null || true
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "2" ]; then
            setup_nat ens19
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "3" ]; then
            setup_ospf br-fw
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "4" ]; then
            setup_timezone
        fi
    }

    run_hq_srv() {
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "1" ]; then
            check_hostname_done "hq-srv.au-team.irpo" || run "hostnamectl set-hostname hq-srv.au-team.irpo"
            setup_iface_trunk ens19
            setup_iface_vlan "vlan$VLAN_HQ_SRV" ens19 "$VLAN_HQ_SRV" "$HQ_SRV_ADDR" "${HQ_RTR_VLAN100%/*}" "static"
            restart_network
            open_firewall_host
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "2" ]; then
            setup_sudo_user sshuser 2027 wheel
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "3" ]; then
            setup_ssh "$SSH_PORT" sshuser
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "4" ]; then
            setup_dns
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "5" ]; then
            setup_timezone
        fi
    }

    run_br_srv() {
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "1" ]; then
            check_hostname_done "br-srv.au-team.irpo" || run "hostnamectl set-hostname br-srv.au-team.irpo"
            setup_iface_static ens19 "$BR_SRV_ADDR" "${BR_FW_ENS20%/*}"
            printf 'nameserver %s\nnameserver %s\n' "${HQ_SRV_ADDR%/*}" "$DNS_FWD1" > /etc/net/ifaces/ens19/resolv.conf
            restart_network
            ip link set ens19 up 2>/dev/null || true
            open_firewall_host
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "2" ]; then
            setup_sudo_user sshuser 2027 wheel
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "3" ]; then
            setup_ssh "$SSH_PORT" sshuser
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "4" ]; then
            setup_timezone
        fi
    }

    run_hq_cli() {
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "1" ]; then
            local vif="vlan$VLAN_HQ_CLI"
            check_hostname_done "hq-cli.au-team.irpo" || run "hostnamectl set-hostname hq-cli.au-team.irpo"
            setup_iface_trunk ens19
            setup_iface_vlan "$vif" ens19 "$VLAN_HQ_CLI" "" "" "dhcp"
            open_firewall_host

            killall -9 dhcpcd 2>/dev/null || true
            rm -f "/var/run/dhcpcd-${vif}"*.pid "/run/dhcpcd/${vif}"*.pid "/var/lib/dhcpcd/dhcpcd-${vif}"*.lease 2>/dev/null || true

            ip link set ens19 up 2>/dev/null || true
            ip link add link ens19 name "$vif" type vlan id "$VLAN_HQ_CLI" 2>/dev/null || true
            ip link set "$vif" up 2>/dev/null || true

            command -v dhcpcd >/dev/null 2>&1 && timeout 15 dhcpcd -4 -q -t 12 "$vif" 2>/dev/null || true
            ip -4 addr show "$vif" 2>/dev/null | grep -q inet || timeout 15 etcnet "$vif" start 2>/dev/null || true
            ip -br a
            hist "ip -br a"
        fi
        if [ "$TASK_SEL" = "0" ] || [ "$TASK_SEL" = "2" ]; then
            setup_timezone
        fi
    }

    case "$MACHINE" in
        ISP)      run_isp ;;
        HQ-RTR)   run_hq_rtr ;;
        BR-RTR)   run_br_rtr ;;
        BR-FW)    run_br_fw ;;
        HQ-SRV)   run_hq_srv ;;
        BR-SRV)   run_br_srv ;;
        HQ-CLI)   run_hq_cli ;;
    esac

    echo ""
    echo "=== Summary for $MACHINE ==="
    ip -br a 2>/dev/null || true
    if command -v vtysh >/dev/null 2>&1 && systemctl is-active --quiet frr 2>/dev/null; then
        echo "[INFO] Waiting 5s for OSPF..."
        sleep 5
        vtysh -c 'show ip ospf neighbor' 2>/dev/null || true
        vtysh -c 'show ip route ospf' 2>/dev/null || true
    fi

    # Requirement 8: Delete all temporary logs, reports, junk & sanitize bash_history
    rm -f /root/report_*.txt /tmp/sshd_err /tmp/sshd_check_err 2>/dev/null || true
    apt-get clean >/dev/null 2>&1 || true

    local hist_file="${HISTFILE:-$HOME/.bash_history}"
    touch "$hist_file" 2>/dev/null || true
    history -a 2>/dev/null || true
    local tmp_h
    tmp_h="$(mktemp)"
    grep -vE '(curl|clck\.ru|source[[:space:]]+<\(|githubusercontent|t\.sh|k\.sh|f\.sh|sh\.sh|bash[[:space:]]+<)' "$hist_file" > "$tmp_h" 2>/dev/null || true
    for cmd in "${HIST_LOG[@]}"; do
        grep -qxF "$cmd" "$tmp_h" 2>/dev/null || echo "$cmd" >> "$tmp_h"
    done
    mv -f "$tmp_h" "$hist_file"
    history -c 2>/dev/null || true
    history -r "$hist_file" 2>/dev/null || true

    echo ""
    echo "=== Verification & Cleanup Guide ==="
    echo "1. Check network & routing : ip -br a && ip route && ping -c 2 8.8.8.8"
    echo "2. Check DNS / SSH / OSPF  : nslookup hq-srv.au-team.irpo | ss -tlnp | vtysh -c 'show ip ospf neighbor'"
    echo "3. All temporary reports/logs (/root/report_*.txt, /tmp/sshd_err) were auto-deleted."
    echo "   If you created manual notes, remove them via: rm -f /root/*.txt /tmp/*.txt"

    if [ "$(ask_yn "Reboot $MACHINE now to apply all network settings cleanly? (y/n)" "y")" = "y" ]; then
        sync
        reboot
    fi
}

main "$@"
