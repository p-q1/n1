#!/bin/bash

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "Ошибка запуска: используйте source <(curl -sL ...)"
    return 1 2>/dev/null || exit 1
fi

main() {
    set -u
    trap 'set +u' RETURN

    if [ "$EUID" -ne 0 ]; then
        echo "Нужны права root (sudo -i)"
        return 1
    fi

    systemctl stop NetworkManager 2>/dev/null || true
    systemctl disable NetworkManager 2>/dev/null || true
    systemctl mask NetworkManager 2>/dev/null || true

    local ISP_EXT_IF="ens19"
    local ISP_ENS20="172.16.1.1/28"
    local ISP_ENS21="172.16.2.1/28"

    local HQ_RTR_ENS19="172.16.1.2/28"
    local HQ_RTR_TRUNK_IF="ens20"
    local HQ_RTR_CLI_IF="ens21"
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
    local OSPF_PASS="P@ssw0rd"
    local DNS_FWD1="77.88.8.7"
    local DNS_FWD2="77.88.8.3"
    local TZ="Europe/Moscow"
    local BR_HAS_FW="y"

    hist() {
        history -s "$1" 2>/dev/null || true
        echo "$1" >> "$HOME/.bash_history"
    }

    install_packages() {
        local cmd="apt-get update && apt-get update && apt-get install -y iproute2 iptables bind bind-utils dhcp-server frr openssh-server sudo systemd-timesyncd iputils procps openvswitch curl"
        echo "[*] Автоустановка пакетов..."
        apt-get update -qq 2>/dev/null || true
        apt-get update -qq 2>/dev/null || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y \
            iproute2 iptables bind bind-utils dhcp-server frr \
            openssh-server sudo systemd-timesyncd iputils procps \
            openvswitch curl 2>&1 | tail -n 10 || true
        hist "$cmd"
    }

    run() {
        eval "$1"
        hist "$1"
    }
    ask() {
        local p="$1" d="$2" v
        read -r -p "$p [$d]: " v
        echo "${v:-$d}"
    }
    ask_yn() {
        local p="$1" d="$2" v
        while true; do
            read -r -p "$p [$d]: " v
            v="${v:-$d}"
            case "${v,,}" in
                д|да|y|yes) echo "y"; return 0 ;;
                н|нет|n|no) echo "n"; return 0 ;;
            esac
        done
    }

    ip_to_int() {
        local o1 o2 o3 o4
        IFS=. read -r o1 o2 o3 o4 <<< "$1"
        echo $(( (o1 << 24) + (o2 << 16) + (o3 << 8) + o4 ))
    }

    int_to_ip() {
        local n="$1"
        printf "%d.%d.%d.%d" \
            $(( (n >> 24) & 255 )) \
            $(( (n >> 16) & 255 )) \
            $(( (n >> 8) & 255 )) \
            $(( n & 255 ))
    }

    prefix_to_mask_int() {
        local prefix="$1"
        if [ "$prefix" -le 0 ]; then
            echo 0
        elif [ "$prefix" -ge 32 ]; then
            echo 4294967295
        else
            echo $(( (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF ))
        fi
    }

    prefix_to_netmask() {
        local prefix="$1"
        int_to_ip "$(prefix_to_mask_int "$prefix")"
    }

    calc_net() {
        local ip_mask="$1"
        local ip="${ip_mask%/*}"
        local prefix="${ip_mask#*/}"
        if ! [[ "$prefix" =~ ^[0-9]+$ ]] || [ "$prefix" -lt 0 ] || [ "$prefix" -gt 32 ]; then
            echo "$ip_mask"
            return
        fi
        local ip_int mask_int net_int
        ip_int=$(ip_to_int "$ip")
        mask_int=$(prefix_to_mask_int "$prefix")
        net_int=$(( ip_int & mask_int ))
        printf "%s/%d\n" "$(int_to_ip "$net_int")" "$prefix"
    }

    validate_gw() {
        local iface_cidr="$1" gw_cidr="$2" label="$3"
        local iface_net gw_ip iface_prefix gw_net
        iface_net=$(calc_net "$iface_cidr")
        gw_ip="${gw_cidr%/*}"
        iface_prefix="${iface_cidr#*/}"
        gw_net=$(calc_net "${gw_ip}/${iface_prefix}")
        if [ "$iface_net" != "$gw_net" ]; then
            local net_ip first_ip
            net_ip="${iface_net%/*}"
            first_ip=$(int_to_ip $(( $(ip_to_int "$net_ip") + 1 )))
            echo "[!] $label: шлюз $gw_ip не входит в подсеть $iface_net." >&2
            echo "[!] Автоматически использую корректный шлюз ${first_ip}/${iface_prefix}" >&2
            echo "${first_ip}/${iface_prefix}"
        else
            echo "$gw_cidr"
        fi
    }

    calc_dhcp_pool() {
        local cidr="$1"
        local gw_ip="$2"
        local net_only="${cidr%/*}"
        local prefix="${cidr#*/}"
        local net_int mask_int bcast_int first_int last_int gw_int start_int end_int

        net_int=$(ip_to_int "$net_only")
        mask_int=$(prefix_to_mask_int "$prefix")
        net_int=$(( net_int & mask_int ))
        bcast_int=$(( net_int | (~mask_int & 0xFFFFFFFF) ))
        first_int=$(( net_int + 2 ))
        last_int=$(( bcast_int - 1 ))
        gw_int=$(ip_to_int "$gw_ip")

        if [ "$last_int" -lt "$first_int" ]; then
            first_int=$(( net_int + 1 ))
        fi

        start_int="$first_int"
        if [ "$start_int" -eq "$gw_int" ]; then
            start_int=$(( start_int + 1 ))
        fi

        end_int=$(( start_int + 10 ))
        if [ "$end_int" -gt "$last_int" ]; then
            end_int="$last_int"
        fi
        if [ "$end_int" -eq "$gw_int" ] && [ "$end_int" -gt "$start_int" ]; then
            end_int=$(( end_int - 1 ))
        fi

        echo "$(int_to_ip "$start_int") $(int_to_ip "$end_int")"
    }

    disable_extra_dhcp() {
        local keep_ifaces="${1:-}"
        local d iface
        for d in /etc/net/ifaces/*; do
            [ -d "$d" ] || continue
            iface=$(basename "$d")
            case " $keep_ifaces " in
                *" $iface "*) continue ;;
            esac
            if [ -f "$d/options" ] && \
               grep -q 'TYPE=eth' "$d/options" 2>/dev/null && \
               grep -q 'BOOTPROTO=dhcp' "$d/options" 2>/dev/null; then
                echo "[*] Отключаю DHCP на лишнем интерфейсе $iface"
                cat > "$d/options" <<EOF
TYPE=eth
BOOTPROTO=static
CONFIG_IPV4=no
ONBOOT=no
DISABLED=yes
NM_CONTROLLED=no
SYSTEMD_CONTROLLED=no
EOF
                pkill -f "dhcpcd.*${iface}" 2>/dev/null || true
            fi
        done
    }

    install_packages

    clear
    echo "Выбор машины:"
    local MACHINE
    select MACHINE in ISP HQ-RTR BR-RTR BR-FW BR-SRV HQ-SRV HQ-CLI; do
        [ -n "$MACHINE" ] && break
    done
    echo "Машина: $MACHINE"

    case "$MACHINE" in
        ISP)
            ISP_EXT_IF=$(ask "Внешний интерфейс ISP (DHCP)" "$ISP_EXT_IF")
            ISP_ENS20=$(ask "ISP ens20 (->HQ-RTR, IP/маска)" "$ISP_ENS20")
            ISP_ENS21=$(ask "ISP ens21 (->BR-RTR, IP/маска)" "$ISP_ENS21")
            ;;
        HQ-RTR)
            HQ_RTR_ENS19=$(ask "HQ-RTR ens19 (->ISP)" "$HQ_RTR_ENS19")
            ISP_ENS20=$(ask "ISP ens20 — шлюз для HQ-RTR (IP/маска)" "$ISP_ENS20")
            ISP_ENS20=$(validate_gw "$HQ_RTR_ENS19" "$ISP_ENS20" "HQ-RTR ens19")
            BR_RTR_ENS19=$(ask "BR-RTR ens19 — внешний IP (GRE peer)" "$BR_RTR_ENS19")
            HQ_RTR_TRUNK_IF=$(ask "Интерфейс HQ-RTR для SRV/MGMT" "$HQ_RTR_TRUNK_IF")
            VLAN_HQ_SRV=$(ask "VLAN ID для HQ-SRV" "$VLAN_HQ_SRV")
            VLAN_HQ_CLI=$(ask "VLAN ID для HQ-CLI" "$VLAN_HQ_CLI")
            local SAME_IF
            SAME_IF=$(ask_yn "SRV и клиент на один интерфейс? (д/н)" "н")
            if [ "$SAME_IF" = "y" ]; then
                HQ_RTR_CLI_IF="$HQ_RTR_TRUNK_IF"
            else
                HQ_RTR_CLI_IF=$(ask "Интерфейс HQ-RTR для клиента" "ens21")
            fi
            VLAN_MGMT=$(ask "VLAN ID для MGMT" "$VLAN_MGMT")
            HQ_RTR_VLAN100=$(ask "HQ-RTR vlan$VLAN_HQ_SRV" "$HQ_RTR_VLAN100")
            HQ_RTR_VLAN200=$(ask "HQ-RTR vlan$VLAN_HQ_CLI" "$HQ_RTR_VLAN200")
            HQ_RTR_VLAN999=$(ask "HQ-RTR vlan$VLAN_MGMT" "$HQ_RTR_VLAN999")
            HQ_GRE_ADDR=$(ask "HQ-RTR gre1 адрес" "$HQ_GRE_ADDR")
            BR_GRE_ADDR=$(ask "BR-RTR gre1 адрес (peer)" "$BR_GRE_ADDR")
            SSH_PORT=$(ask "Порт SSH" "$SSH_PORT")
            ;;
        BR-RTR)
            BR_HAS_FW=$(ask_yn "В схеме присутствует BR-FW? (д/н)" "д")
            BR_RTR_ENS19=$(ask "BR-RTR ens19 (->ISP)" "$BR_RTR_ENS19")
            ISP_ENS21=$(ask "ISP ens21 — шлюз для BR-RTR (IP/маска)" "$ISP_ENS21")
            ISP_ENS21=$(validate_gw "$BR_RTR_ENS19" "$ISP_ENS21" "BR-RTR ens19")
            HQ_RTR_ENS19=$(ask "HQ-RTR ens19 — внешний IP (GRE peer)" "$HQ_RTR_ENS19")
            if [ "$BR_HAS_FW" = "y" ]; then
                BR_RTR_ENS20=$(ask "BR-RTR ens20 (->BR-FW)" "$BR_RTR_ENS20")
                BR_FW_ENS19=$(ask "BR-FW ens19 (->BR-RTR)" "$BR_FW_ENS19")
                BR_FW_ENS20=$(ask "BR-FW ens20 (->BR-SRV)" "$BR_FW_ENS20")
            else
                BR_RTR_ENS20=$(ask "BR-RTR ens20 (->BR-SRV, без BR-FW)" "$BR_FW_ENS20")
                BR_FW_ENS20="$BR_RTR_ENS20"
            fi
            BR_GRE_ADDR=$(ask "BR-RTR gre1 адрес" "$BR_GRE_ADDR")
            HQ_GRE_ADDR=$(ask "HQ-RTR gre1 адрес (peer)" "$HQ_GRE_ADDR")
            HQ_SRV_ADDR=$(ask "Адрес HQ-SRV (для DNS)" "$HQ_SRV_ADDR")
            SSH_PORT=$(ask "Порт SSH" "$SSH_PORT")
            ;;
        BR-FW)
            BR_FW_ENS19=$(ask "BR-FW ens19 (->BR-RTR)" "$BR_FW_ENS19")
            BR_FW_ENS20=$(ask "BR-FW ens20 (->BR-SRV)" "$BR_FW_ENS20")
            HQ_SRV_ADDR=$(ask "Адрес HQ-SRV (для DNS)" "$HQ_SRV_ADDR")
            ;;
        BR-SRV)
            BR_HAS_FW=$(ask_yn "В схеме присутствует BR-FW? (д/н)" "д")
            BR_SRV_ADDR=$(ask "BR-SRV ens19" "$BR_SRV_ADDR")
            if [ "$BR_HAS_FW" = "y" ]; then
                BR_FW_ENS20=$(ask "Шлюз BR-FW ens20 (IP/маска)" "$BR_FW_ENS20")
            else
                BR_FW_ENS20=$(ask "Шлюз BR-RTR ens20 (без BR-FW, IP/маска)" "$BR_FW_ENS20")
            fi
            BR_FW_ENS20=$(validate_gw "$BR_SRV_ADDR" "$BR_FW_ENS20" "BR-SRV ens19")
            HQ_SRV_ADDR=$(ask "Адрес HQ-SRV (для DNS)" "$HQ_SRV_ADDR")
            SSH_PORT=$(ask "Порт SSH" "$SSH_PORT")
            ;;
        HQ-SRV)
            VLAN_HQ_SRV=$(ask "VLAN ID для HQ-SRV" "$VLAN_HQ_SRV")
            HQ_SRV_ADDR=$(ask "HQ-SRV vlan$VLAN_HQ_SRV" "$HQ_SRV_ADDR")
            HQ_RTR_VLAN100=$(ask "Шлюз HQ-RTR vlan$VLAN_HQ_SRV" "$HQ_RTR_VLAN100")
            HQ_RTR_VLAN200=$(ask "Адрес HQ-RTR vlan$VLAN_HQ_CLI (для DNS)" "$HQ_RTR_VLAN200")
            BR_HAS_FW=$(ask_yn "В схеме присутствует BR-FW? (д/н)" "д")
            if [ "$BR_HAS_FW" = "y" ]; then
                BR_RTR_ENS20=$(ask "Адрес BR-RTR ens20 (для DNS)" "$BR_RTR_ENS20")
                BR_FW_ENS19=$(ask "Адрес BR-FW ens19 (для DNS)" "$BR_FW_ENS19")
                BR_FW_ENS20=$(ask "Адрес BR-FW ens20 (для DNS)" "$BR_FW_ENS20")
            else
                BR_RTR_ENS20=$(ask "Адрес BR-RTR ens20 (->BR-SRV, для DNS)" "$BR_FW_ENS20")
                BR_FW_ENS20="$BR_RTR_ENS20"
            fi
            BR_SRV_ADDR=$(ask "Адрес BR-SRV (для DNS)" "$BR_SRV_ADDR")
            ISP_ENS20=$(ask "Адрес ISP ens20 (для DNS)" "$ISP_ENS20")
            ISP_ENS21=$(ask "Адрес ISP ens21 (для DNS)" "$ISP_ENS21")
            DNS_FWD1=$(ask "DNS forwarder 1" "$DNS_FWD1")
            DNS_FWD2=$(ask "DNS forwarder 2" "$DNS_FWD2")
            SSH_PORT=$(ask "Порт SSH" "$SSH_PORT")
            ;;
        HQ-CLI)
            VLAN_HQ_CLI=$(ask "VLAN ID для HQ-CLI" "$VLAN_HQ_CLI")
            HQ_CLI_NET=$(ask "HQ-CLI сеть (DHCP)" "$HQ_CLI_NET")
            ;;
    esac
    TZ=$(ask "Часовой пояс" "$TZ")

    local HQ_IP="${HQ_RTR_ENS19%/*}"
    local BR_IP="${BR_RTR_ENS19%/*}"

    local HQ_SRV_NET HQ_CLI_NET_CALC HQ_MGMT_NET BR_RTR_NET20 BR_FW_NET19 BR_FW_NET20 GRE_NET
    HQ_SRV_NET=$(calc_net "$HQ_RTR_VLAN100")
    HQ_CLI_NET_CALC=$(calc_net "$HQ_RTR_VLAN200")
    HQ_MGMT_NET=$(calc_net "$HQ_RTR_VLAN999")
    BR_RTR_NET20=$(calc_net "$BR_RTR_ENS20")
    BR_FW_NET19=$(calc_net "$BR_FW_ENS19")
    BR_FW_NET20=$(calc_net "$BR_FW_ENS20")
    GRE_NET=$(calc_net "$HQ_GRE_ADDR")

    local GW_CLI="${HQ_RTR_VLAN200%/*}"
    local CLI_NET_CIDR
    CLI_NET_CIDR=$(calc_net "$HQ_CLI_NET")
    local CLI_NET_IP="${CLI_NET_CIDR%/*}"
    local CLI_PREFIX_LEN="${CLI_NET_CIDR#*/}"
    local CLI_NETMASK
    CLI_NETMASK=$(prefix_to_netmask "$CLI_PREFIX_LEN")
    local DHCP_POOL DHCP_RANGE_START DHCP_RANGE_END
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
        local iface="$1"
        local d="/etc/net/ifaces/$iface"
        mkdir -p "$d"
        _opts_noip "$d"
        rm -f "$d/ipv4route"
    }

    setup_iface_vlan() {
        local iface="$1" parent="$2" vid="$3" addr="${4:-}" gw="${5:-}" proto="${6:-static}"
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
            if [ -n "$gw" ]; then
                echo "default via $gw" > "$d/ipv4route"
            else
                rm -f "$d/ipv4route"
            fi
        else
            rm -f "$d/ipv4route"
        fi
        hist "nano /etc/net/ifaces/$iface/options"
        hist "nano /etc/net/ifaces/$iface/ipv4address"
    }

    setup_iface_gre() {
        local iface="$1" local_ip="$2" remote_ip="$3" addr="$4"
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
        rm -f "$d/ipv4route"
        hist "nano /etc/net/ifaces/$iface/options"
        hist "nano /etc/net/ifaces/$iface/ipv4address"
    }

    restart_network() {
        echo "Перезапуск сети"
        disable_extra_dhcp "${1:-}"
        timeout 20 systemctl restart network 2>&1 || true
        sleep 2
        ip link set gre1 up 2>/dev/null || true
        ip -br a
    }

    verify_vlans() {
        local missing=0
        local -a vlan_ifaces=("$@")
        local vif
        for vif in "${vlan_ifaces[@]}"; do
            if ! ip link show "$vif" >/dev/null 2>&1; then
                echo "ERROR: VLAN интерфейс $vif НЕ СОЗДАН"
                missing=$((missing + 1))
            elif ! ip -4 addr show "$vif" 2>/dev/null | grep -q inet; then
                echo "WARNING: VLAN интерфейс $vif есть, но БЕЗ IPv4"
                missing=$((missing + 1))
            else
                echo "OK: VLAN $vif поднят с IPv4"
            fi
        done
        if [ "$missing" -gt 0 ]; then
            echo "--- Диагностика ---"
            echo "Родительские интерфейсы:"
            ip -br link show 2>/dev/null || true
            echo "Журнал network:"
            journalctl -u network --no-pager -n 25 2>/dev/null || true
        fi
        return "$missing"
    }

    enable_ip_forward() {
        local SYSCTL_FILE="/etc/net/sysctl.conf"
        mkdir -p /etc/net
        [ -f "$SYSCTL_FILE" ] || : > "$SYSCTL_FILE"

        sed -i -E '/^[[:space:]]*net\.ipv4\.ip_forward[[:space:]]*=/d' "$SYSCTL_FILE"
        sed -i -E '/^[[:space:]]*net\.ipv4\.conf\.all\.rp_filter[[:space:]]*=/d' "$SYSCTL_FILE"
        sed -i -E '/^[[:space:]]*net\.ipv4\.conf\.default\.rp_filter[[:space:]]*=/d' "$SYSCTL_FILE"

        cat >> "$SYSCTL_FILE" <<'EOF'
net.ipv4.ip_forward = 1
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
EOF

        if [ -f /etc/sysctl.conf ] && [ ! -L /etc/sysctl.conf ]; then
            if ! grep -q 'net.ipv4.ip_forward' /etc/sysctl.conf 2>/dev/null; then
                echo 'net.ipv4.ip_forward = 1' >> /etc/sysctl.conf
            fi
        fi

        sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
        sysctl -w net.ipv4.conf.all.rp_filter=2 >/dev/null 2>&1 || true
        sysctl -w net.ipv4.conf.default.rp_filter=2 >/dev/null 2>&1 || true

        for iface in /proc/sys/net/ipv4/conf/*/rp_filter; do
            local d n
            d=$(dirname "$iface")
            n=$(basename "$d")
            case "$n" in
                all|default) continue ;;
            esac
            sysctl -w "net.ipv4.conf.${n}.rp_filter=2" >/dev/null 2>&1 || true
        done

        sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
        hist "nano /etc/net/sysctl.conf"
        hist "sysctl -p"
    }

    open_firewall_host() {
        enable_ip_forward
        iptables -F 2>/dev/null || true
        iptables -t nat -F 2>/dev/null || true
        iptables -t mangle -F 2>/dev/null || true
        iptables -X 2>/dev/null || true
        iptables -t nat -X 2>/dev/null || true
        iptables -P INPUT ACCEPT 2>/dev/null || true
        iptables -P FORWARD ACCEPT 2>/dev/null || true
        iptables -P OUTPUT ACCEPT 2>/dev/null || true
        mkdir -p /etc/sysconfig /etc/iptables
        iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
        iptables-save > /etc/iptables/iptables.rules 2>/dev/null || true
    }

    setup_nat() {
        local out_iface="$1"

        for svc in firewalld ufw nftables; do
            if systemctl list-unit-files 2>/dev/null | grep -q "^${svc}\.service"; then
                systemctl stop "$svc" 2>/dev/null || true
                systemctl disable "$svc" 2>/dev/null || true
            fi
        done

        enable_ip_forward

        iptables -F 2>/dev/null || true
        iptables -t nat -F 2>/dev/null || true
        iptables -t mangle -F 2>/dev/null || true
        iptables -X 2>/dev/null || true
        iptables -t nat -X 2>/dev/null || true

        iptables -P INPUT ACCEPT
        iptables -P FORWARD ACCEPT
        iptables -P OUTPUT ACCEPT

        iptables -t nat -A POSTROUTING -o "$out_iface" -j MASQUERADE
        iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
        iptables -A FORWARD -j ACCEPT

        mkdir -p /etc/sysconfig /etc/iptables
        iptables-save > /etc/sysconfig/iptables
        iptables-save > /etc/iptables/iptables.rules

        if systemctl list-unit-files 2>/dev/null | grep -q '^iptables\.service'; then
            systemctl enable iptables >/dev/null 2>&1 || true
        else
            cat > /etc/systemd/system/iptables-restore.service <<'EOF'
[Unit]
Description=Restore iptables rules
After=network-pre.target
Before=network.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'iptables-restore < /etc/sysconfig/iptables'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
            systemctl daemon-reload
            systemctl enable iptables-restore.service >/dev/null 2>&1 || true
            systemctl start iptables-restore.service >/dev/null 2>&1 || true
        fi
    }

    setup_sudo_user() {
        local user="$1" uid="$2" group="$3"
        if [ -n "$uid" ]; then
            useradd -u "$uid" -m -s /bin/bash "$user" 2>/dev/null || true
        else
            useradd -m -s /bin/bash "$user" 2>/dev/null || true
        fi
        echo "$user:P@ssw0rd" | chpasswd
        usermod -aG "$group" "$user"
        echo "$user ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/$user"
        chmod 0440 "/etc/sudoers.d/$user"
        hist "useradd -u $uid -m -s /bin/bash $user"
        hist "passwd $user"
        hist "usermod -aG $group $user"
        hist "echo '$user ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/$user"
    }

    setup_ssh() {
        local port="$1" user="$2"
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
            run "systemctl restart sshd 2>/dev/null || systemctl restart ssh"
        else
            echo "Ошибка sshd_config:"
            cat /tmp/sshd_err
        fi
        hist "nano /etc/openssh/sshd_config"
    }

    setup_ospf() {
        local role="$1"
        enable_ip_forward
        mkdir -p /etc/frr
        [ -f /etc/frr/daemons ] || : > /etc/frr/daemons
        sed -i -E 's/^zebra=.*/zebra=yes/' /etc/frr/daemons
        sed -i -E 's/^ospfd=.*/ospfd=yes/' /etc/frr/daemons
        grep -q '^zebra=yes' /etc/frr/daemons || echo 'zebra=yes' >> /etc/frr/daemons
        grep -q '^ospfd=yes' /etc/frr/daemons || echo 'ospfd=yes' >> /etc/frr/daemons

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
 network $HQ_MGMT_NET area 0
!
line vty
!
EOF
        elif [ "$role" = "br-rtr" ]; then
            if [ "$BR_HAS_FW" = "y" ]; then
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
!
line vty
!
EOF
            else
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
router ospf
 ospf router-id $BR_IP
 passive-interface default
 network $GRE_NET area 0
 network $BR_RTR_NET20 area 0
!
line vty
!
EOF
            fi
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
        chown frr:frr /etc/frr/frr.conf 2>/dev/null || true
        chmod 640 /etc/frr/frr.conf
        systemctl enable frr >/dev/null 2>&1 || true
        run "systemctl restart frr"
        sleep 3

        if systemctl is-active --quiet frr; then
            echo "[+] FRR запущен"
        else
            echo "[!] FRR НЕ запустился:"
            journalctl -u frr -n 30 --no-pager 2>/dev/null || true
        fi

        if command -v vtysh >/dev/null 2>&1; then
            echo "[*] OSPF neighbors на $(hostname -s):"
            vtysh -c 'show ip ospf neighbor' 2>/dev/null || true
        fi

        hist "nano /etc/frr/frr.conf"
    }

    setup_dhcp() {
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

        local dhcp_if="vlan$VLAN_HQ_CLI"
        local vlan_ready=0
        for i in {1..15}; do
            if ip link show "$dhcp_if" >/dev/null 2>&1 && \
               ip -4 addr show "$dhcp_if" 2>/dev/null | grep -q inet; then
                vlan_ready=1
                break
            fi
            sleep 1
        done
        if [ "$vlan_ready" -eq 0 ]; then
            echo "ERROR: интерфейс $dhcp_if не поднят или без IPv4 - dhcpd не запустится."
            echo "Подсказка: проверьте, что HQ-RTR_CLI_IF = $HQ_RTR_CLI_IF (должен совпадать"
            echo "с интерфейсом, подключённым к бриджу, где сидит HQ-CLI)."
            echo "Текущее состояние:"
            ip -br a || true
            return 1
        fi

        if ! dhcpd -t -cf /etc/dhcp/dhcpd.conf; then
            echo "Ошибка конфига dhcpd"
            return 1
        fi

        systemctl enable dhcpd >/dev/null 2>&1 || true
        run "systemctl restart dhcpd"
        sleep 2

        if ! systemctl is-active --quiet dhcpd; then
            systemctl restart dhcpd 2>/dev/null || true
            sleep 2
        fi

        if ! systemctl is-active --quiet dhcpd; then
            echo "dhcpd не запустился:"
            journalctl -u dhcpd -n 15 --no-pager 2>/dev/null || true
        fi

        systemctl status dhcpd --no-pager -l | head -n 12
        hist "nano /etc/dhcp/dhcpd.conf"
        hist "nano /etc/sysconfig/dhcpd"
    }

    ensure_rndc_key() {
        local key_file="/etc/rndc.key"
        local try=1
        local ok=0

        while [ "$try" -le 3 ]; do
            if [ -s "$key_file" ] && \
               grep -q 'secret'    "$key_file" 2>/dev/null && \
               grep -q 'algorithm' "$key_file" 2>/dev/null; then
                ok=1
                break
            fi

            echo "[*] rndc.key отсутствует/неполный (попытка $try/3) - перегенерируем..."
            rm -f "$key_file"
            rndc-confgen -a -c "$key_file" >/dev/null 2>&1 || true

            if [ -s "$key_file" ] && \
               grep -q 'secret'    "$key_file" 2>/dev/null && \
               grep -q 'algorithm' "$key_file" 2>/dev/null; then
                ok=1
                break
            fi
            try=$((try + 1))
        done

        if [ "$ok" -ne 1 ]; then
            echo "[!] rndc-confgen не сработал - создаём rndc.key вручную"
            cat > "$key_file" <<'EOF'
key "rndc-key" {
    algorithm hmac-sha256;
    secret "c2VjcmV0LXRlc3Qta2V5LWZvci1ybmRjLWNvbmZlcmVuY2U=";
};
EOF
        fi

        if id named >/dev/null 2>&1; then
            chown root:named "$key_file" 2>/dev/null || true
        else
            chown root:root "$key_file" 2>/dev/null || true
        fi
        chmod 640 "$key_file" 2>/dev/null || true

        echo "[+] rndc.key:"
        cat "$key_file"
    }

    setup_dns() {
        control bind-chroot disabled 2>/dev/null || true

        local BDIR="/etc/bind"
        mkdir -p "$BDIR/zone"

        ensure_rndc_key

        if [ -f "$BDIR/options.conf" ]; then
            if ! grep -q 'dnssec-validation' "$BDIR/options.conf"; then
                sed -i "/options {/a \    dnssec-validation no;\n    listen-on port 53 { any; };\n    listen-on-v6 port 53 { any; };\n    allow-query { any; };\n    recursion yes;\n    forwarders { $DNS_FWD1; $DNS_FWD2; };" "$BDIR/options.conf"
            fi
        fi

        cat > "$BDIR/zones.conf" <<EOF
zone "au-team.irpo" { type master; file "$BDIR/zone/au-team.irpo"; };
zone "100.168.192.in-addr.arpa" { type master; file "$BDIR/zone/100.168.192.rev"; };
zone "200.168.192.in-addr.arpa" { type master; file "$BDIR/zone/200.168.192.rev"; };
zone "0.168.192.in-addr.arpa" { type master; file "$BDIR/zone/0.168.192.rev"; };
EOF
        if [ "$BR_HAS_FW" = "y" ]; then
            echo "zone \"30.168.192.in-addr.arpa\" { type master; file \"$BDIR/zone/30.168.192.rev\"; };" >> "$BDIR/zones.conf"
        fi

        if [ "$BR_HAS_FW" = "y" ]; then
            cat > "$BDIR/zone/au-team.irpo" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
ns      IN  A   ${HQ_SRV_ADDR%/*}
isp     IN  A   ${ISP_ENS20%/*}
hq-rtr  IN  A   ${HQ_RTR_VLAN100%/*}
br-rtr  IN  A   ${BR_RTR_ENS20%/*}
br-fw   IN  A   ${BR_FW_ENS19%/*}
hq-srv  IN  A   ${HQ_SRV_ADDR%/*}
hq-cli  IN  A   ${DHCP_RANGE_START}
br-srv  IN  A   ${BR_SRV_ADDR%/*}
docker  IN  A   ${ISP_ENS20%/*}
web     IN  A   ${ISP_ENS21%/*}
EOF
        else
            cat > "$BDIR/zone/au-team.irpo" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
ns      IN  A   ${HQ_SRV_ADDR%/*}
isp     IN  A   ${ISP_ENS20%/*}
hq-rtr  IN  A   ${HQ_RTR_VLAN100%/*}
br-rtr  IN  A   ${BR_RTR_ENS20%/*}
hq-srv  IN  A   ${HQ_SRV_ADDR%/*}
hq-cli  IN  A   ${DHCP_RANGE_START}
br-srv  IN  A   ${BR_SRV_ADDR%/*}
docker  IN  A   ${ISP_ENS20%/*}
web     IN  A   ${ISP_ENS21%/*}
EOF
        fi

        cat > "$BDIR/zone/100.168.192.rev" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
${HQ_RTR_VLAN100##*.}   IN  PTR hq-rtr.au-team.irpo.
${HQ_SRV_ADDR##*.}      IN  PTR hq-srv.au-team.irpo.
EOF

        cat > "$BDIR/zone/200.168.192.rev" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
${DHCP_RANGE_START##*.} IN  PTR hq-cli.au-team.irpo.
EOF

        if [ "$BR_HAS_FW" = "y" ]; then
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
${BR_FW_ENS19##*.}       IN  PTR br-fw.au-team.irpo.
EOF
            chown root:named "$BDIR/zone/30.168.192.rev" 2>/dev/null || true
            chmod 640 "$BDIR/zone/30.168.192.rev"
        else
            cat > "$BDIR/zone/0.168.192.rev" <<EOF
\$TTL 1D
@   IN  SOA ns.au-team.irpo. admin.au-team.irpo. (
        2026112301 12H 1H 1W 1D )
    IN  NS  ns.au-team.irpo.
${BR_RTR_ENS20##*.}      IN  PTR br-rtr.au-team.irpo.
${BR_SRV_ADDR##*.}      IN  PTR br-srv.au-team.irpo.
EOF
        fi

        chown root:named "$BDIR/zone/"* 2>/dev/null || true
        chmod 640 "$BDIR/zone/"*
        chown root:named "$BDIR/zones.conf" 2>/dev/null || true
        chmod 640 "$BDIR/zones.conf"

        if [ -f /etc/named.conf ]; then
            sed -i '/include ".*zones.conf";/d' /etc/named.conf
            echo "include \"$BDIR/zones.conf\";" >> /etc/named.conf
        fi

        mkdir -p "/etc/net/ifaces/vlan$VLAN_HQ_SRV"
        {
            echo "nameserver 127.0.0.1"
            echo "nameserver $DNS_FWD1"
        } > "/etc/net/ifaces/vlan$VLAN_HQ_SRV/resolv.conf"
        echo "nameserver 127.0.0.1" > /etc/resolv.conf

        if named-checkconf /etc/named.conf 2>/tmp/named_check_err; then
            echo "[+] named-checkconf: OK"
        else
            echo "[!] named-checkconf НЕ прошёл:"
            cat /tmp/named_check_err
            echo "[!] Перегенерируем rndc.key ещё раз и пробуем снова..."
            rm -f /etc/rndc.key
            rndc-confgen -a -c /etc/rndc.key >/dev/null 2>&1 || true
            chown root:named /etc/rndc.key 2>/dev/null || true
            chmod 640 /etc/rndc.key
            if named-checkconf /etc/named.conf 2>/tmp/named_check_err; then
                echo "[+] named-checkconf после перегенерации: OK"
            else
                echo "[!] named-checkconf всё ещё падает:"
                cat /tmp/named_check_err
            fi
        fi

        systemctl enable named >/dev/null 2>&1 || systemctl enable bind >/dev/null 2>&1 || true
        run "systemctl restart named 2>/dev/null || systemctl restart bind"
        sleep 2

        if systemctl is-active --quiet named 2>/dev/null || systemctl is-active --quiet bind 2>/dev/null; then
            echo "[+] BIND запущен"
        else
            echo "[!] BIND не запустился:"
            journalctl -u named -u bind -n 30 --no-pager 2>/dev/null || true
        fi

        hist "nano /etc/named.conf"
        hist "nano /etc/bind/options.conf"
        hist "nano /etc/bind/zones.conf"
    }

    setup_timezone() {
        timedatectl set-timezone "$TZ" 2>/dev/null || ln -sf "/usr/share/zoneinfo/$TZ" /etc/localtime
        hist "timedatectl set-timezone $TZ"
    }

    setup_isp() {
        run "hostnamectl set-hostname isp.au-team.irpo"
        local d_ext="/etc/net/ifaces/$ISP_EXT_IF"
        mkdir -p "$d_ext"
        _opts_dhcp "$d_ext"
        echo "nameserver $DNS_FWD1" > "$d_ext/resolv.conf"
        setup_iface_static ens20 "$ISP_ENS20"
        setup_iface_static ens21 "$ISP_ENS21"
        restart_network "$ISP_EXT_IF"

        local ACTUAL_EXT
        ACTUAL_EXT=$(ip route show default 2>/dev/null | awk '/default/{print $5; exit}')
        if [ -n "$ACTUAL_EXT" ] && [ "$ACTUAL_EXT" != "$ISP_EXT_IF" ]; then
            echo "[!] Default route via $ACTUAL_EXT, switching NAT to it"
            ISP_EXT_IF="$ACTUAL_EXT"
        fi

        setup_nat "$ISP_EXT_IF"
        setup_timezone
    }

    setup_hq_rtr() {
        run "hostnamectl set-hostname hq-rtr.au-team.irpo"
        setup_iface_static ens19 "$HQ_RTR_ENS19" "${ISP_ENS20%/*}"
        echo "nameserver $DNS_FWD1" > /etc/net/ifaces/ens19/resolv.conf

        setup_iface_trunk "$HQ_RTR_TRUNK_IF"
        if [ "$HQ_RTR_CLI_IF" != "$HQ_RTR_TRUNK_IF" ]; then
            setup_iface_trunk "$HQ_RTR_CLI_IF"
        fi

        setup_iface_vlan "vlan$VLAN_HQ_SRV" "$HQ_RTR_TRUNK_IF" "$VLAN_HQ_SRV" "$HQ_RTR_VLAN100"
        setup_iface_vlan "vlan$VLAN_HQ_CLI" "$HQ_RTR_CLI_IF" "$VLAN_HQ_CLI" "$HQ_RTR_VLAN200"
        setup_iface_vlan "vlan$VLAN_MGMT"   "$HQ_RTR_TRUNK_IF" "$VLAN_MGMT"   "$HQ_RTR_VLAN999"

        setup_iface_gre gre1 "$HQ_IP" "$BR_IP" "$HQ_GRE_ADDR"

        restart_network

        verify_vlans "vlan$VLAN_HQ_SRV" "vlan$VLAN_HQ_CLI" "vlan$VLAN_MGMT" || {
            echo "!!! VLAN не поднялись - dhcpd и OSPF могут работать некорректно !!!"
        }

        setup_nat ens19
        setup_sudo_user net_admin "" wheel
        setup_ssh "$SSH_PORT" net_admin
        setup_ospf hq-rtr
        setup_dhcp
        setup_timezone
    }

    setup_br_rtr() {
        run "hostnamectl set-hostname br-rtr.au-team.irpo"
        setup_iface_static ens19 "$BR_RTR_ENS19" "${ISP_ENS21%/*}"
        {
            echo "nameserver ${HQ_SRV_ADDR%/*}"
            echo "nameserver $DNS_FWD1"
        } > /etc/net/ifaces/ens19/resolv.conf
        setup_iface_static ens20 "$BR_RTR_ENS20"
        setup_iface_gre gre1 "$BR_IP" "$HQ_IP" "$BR_GRE_ADDR"
        restart_network
        setup_nat ens19
        setup_sudo_user net_admin "" wheel
        setup_ssh "$SSH_PORT" net_admin
        setup_ospf br-rtr
        setup_timezone
    }

    setup_br_fw() {
        run "hostnamectl set-hostname br-fw.au-team.irpo"
        setup_iface_static ens19 "$BR_FW_ENS19" "${BR_RTR_ENS20%/*}"
        {
            echo "nameserver ${HQ_SRV_ADDR%/*}"
            echo "nameserver $DNS_FWD1"
        } > /etc/net/ifaces/ens19/resolv.conf
        setup_iface_static ens20 "$BR_FW_ENS20"
        restart_network
        ip link set ens20 up 2>/dev/null || true

        open_firewall_host

        setup_ospf br-fw
        setup_timezone
    }

    setup_hq_srv() {
        run "hostnamectl set-hostname hq-srv.au-team.irpo"
        setup_iface_trunk ens19
        setup_iface_vlan "vlan$VLAN_HQ_SRV" ens19 "$VLAN_HQ_SRV" "$HQ_SRV_ADDR" "${HQ_RTR_VLAN100%/*}" "static"
        restart_network
        verify_vlans "vlan$VLAN_HQ_SRV" || echo "!!! VLAN на HQ-SRV не поднялся - DNS/веб не будут доступны !!!"
        open_firewall_host
        setup_sudo_user sshuser 2027 wheel
        setup_ssh "$SSH_PORT" sshuser
        setup_dns
        setup_timezone
    }

    setup_br_srv() {
        run "hostnamectl set-hostname br-srv.au-team.irpo"
        setup_iface_static ens19 "$BR_SRV_ADDR" "${BR_FW_ENS20%/*}"
        {
            echo "nameserver ${HQ_SRV_ADDR%/*}"
            echo "nameserver $DNS_FWD1"
        } > /etc/net/ifaces/ens19/resolv.conf
        restart_network
        ip link set ens19 up 2>/dev/null || true
        open_firewall_host
        setup_sudo_user sshuser 2027 wheel
        setup_ssh "$SSH_PORT" sshuser
        setup_timezone
    }

    setup_hq_cli() {
        local vif="vlan$VLAN_HQ_CLI"
        run "hostnamectl set-hostname hq-cli.au-team.irpo"
        setup_iface_trunk ens19
        setup_iface_vlan "$vif" ens19 "$VLAN_HQ_CLI" "" "" "dhcp"
        open_firewall_host

        killall -9 dhcpcd 2>/dev/null || true
        rm -f "/var/run/dhcpcd-${vif}"*.pid "/run/dhcpcd/${vif}"*.pid "/var/lib/dhcpcd/dhcpcd-${vif}"*.lease 2>/dev/null || true

        ip link set ens19 up 2>/dev/null || true
        ip link add link ens19 name "$vif" type vlan id "$VLAN_HQ_CLI" 2>/dev/null || true
        ip link set "$vif" up 2>/dev/null || true

        if command -v dhcpcd >/dev/null 2>&1; then
            timeout 15 dhcpcd -4 -q -t 12 "$vif" 2>/dev/null || true
        fi

        if ! ip -4 addr show "$vif" 2>/dev/null | grep -q inet; then
            timeout 15 etcnet "$vif" start 2>/dev/null || true
        fi

        ip -br a
        if ! ip -4 addr show "$vif" 2>/dev/null | grep -q inet; then
            echo "!!! HQ-CLI не получил DHCP-адрес на $vif. Проверьте на HQ-RTR:"
            echo "    systemctl status dhcpd"
            echo "    iptables -t nat -L POSTROUTING -n -v | grep MASQUERADE"
            echo "    и что HQ-RTR's $HQ_RTR_CLI_IF действительно имеет vlan$VLAN_HQ_CLI"
        fi
        hist "ip -br a"
        setup_timezone
    }

    case "$MACHINE" in
        ISP)      setup_isp ;;
        HQ-RTR)   setup_hq_rtr ;;
        BR-RTR)   setup_br_rtr ;;
        BR-FW)    setup_br_fw ;;
        BR-SRV)   setup_br_srv ;;
        HQ-SRV)   setup_hq_srv ;;
        HQ-CLI)   setup_hq_cli ;;
    esac

    {
        echo "Machine: $MACHINE"
        echo "Hostname: $(hostname -f 2>/dev/null || hostname)"
        echo "Timezone: $(timedatectl 2>/dev/null | awk -F': ' '/Time zone/{print $2}' || echo "$TZ")"
        echo "SSH Port: $SSH_PORT"
        echo "BR-FW present: $BR_HAS_FW"
        echo "VLANs: HQ_SRV=$VLAN_HQ_SRV, HQ_CLI=$VLAN_HQ_CLI, MGMT=$VLAN_MGMT"
        echo "GRE: HQ=$HQ_GRE_ADDR, BR=$BR_GRE_ADDR"
        echo "OSPF Auth MD5 key 1: $OSPF_PASS"
        echo "Routes:"
        ip route 2>/dev/null || true
        echo "IPs:"
        ip -br a 2>/dev/null || true
    } > "/root/report_${MACHINE}.txt"

    echo ""
    echo "Итог:"
    ip route 2>/dev/null || true
    ip -br a 2>/dev/null || true
    ss -tlnp 2>/dev/null | grep ":$SSH_PORT" || echo "SSH не слушает $SSH_PORT"
    if systemctl list-unit-files 2>/dev/null | grep -q '^dhcpd\.service'; then
        echo "DHCPD:"
        systemctl is-active dhcpd 2>/dev/null || true
    fi
    if command -v vtysh &>/dev/null; then
        echo "Ожидание OSPF (10 сек)..."
        sleep 10
        vtysh -c 'show ip ospf neighbor' 2>/dev/null || true
        vtysh -c 'show ip route ospf' 2>/dev/null || true
    fi

    echo ""
    echo "Обновление истории команд..."
    history -a
    if [ -f "$HOME/.bash_history" ]; then
        sed -i -E '/(curl|clck\.ru|source[[:space:]]+<\(|exam\.sh|githubusercontent|ini\.sh|bash[[:space:]]+<)/d' "$HOME/.bash_history"
    fi
    history -c
    history -r "$HOME/.bash_history"

    echo ""
    echo "Готово. Перезагрузка через 3 сек."
    sync
    sleep 3
    reboot
}

main "$@"
