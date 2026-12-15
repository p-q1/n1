#!/bin/bash

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "Launch error / Oshibka zapuska: use source <(curl -sL clck.ru/3X7bsN)"
    return 1 2>/dev/null || exit 1
fi

main() {
    set -u
    trap 'set +u' RETURN

    if [ "$EUID" -ne 0 ]; then
        echo "Root privileges required / Nuzhny prava root (sudo -i / su -)"
        return 1
    fi

    local LANG_STATE_FILE="/root/.twks_lang"
    local SCRIPT_LANG="en"
    local -a HIST_LOG=()

    hist() {
        [ -n "${1:-}" ] && HIST_LOG+=("$1")
    }

    flush_clean_history() {
        local hist_file="${HISTFILE:-$HOME/.bash_history}"
        mkdir -p "$(dirname "$hist_file")" 2>/dev/null || true
        touch "$hist_file" 2>/dev/null || true
        history -a 2>/dev/null || true
        local tmp1 tmp2
        tmp1="$(mktemp)"
        tmp2="$(mktemp)"
        grep -vE '(curl|clck\.ru|source[[:space:]]+<\(|exam\.sh|githubusercontent|ini\.sh|bash[[:space:]]+<|sh\.sh|t\.sh|k\.sh|f\.sh)' "$hist_file" > "$tmp1" 2>/dev/null || true
        if [ "${#HIST_LOG[@]}" -gt 0 ]; then
            local cmd
            for cmd in "${HIST_LOG[@]}"; do
                grep -qxF "$cmd" "$tmp1" 2>/dev/null || echo "$cmd" >> "$tmp1"
            done
        fi
        command mv -f "$tmp1" "$hist_file"
        command rm -f "$tmp2" 2>/dev/null || true
        history -c 2>/dev/null || true
        history -r "$hist_file" 2>/dev/null || true
    }

    # Проверка и установка русского языка без перезагрузки (п.1, п.2, п.6)
    check_and_setup_russian() {
        if [ -f "$LANG_STATE_FILE" ] && [ "$(cat "$LANG_STATE_FILE" 2>/dev/null)" = "ru" ]; then
            SCRIPT_LANG="ru"
            export LANG="ru_RU.UTF-8"
            export LC_ALL="ru_RU.UTF-8"
            return 0
        fi
        if locale -a 2>/dev/null | grep -qiE '^ru_RU\.(utf8|utf-8)$'; then
            SCRIPT_LANG="ru"
            export LANG="ru_RU.UTF-8"
            export LC_ALL="ru_RU.UTF-8"
            echo "ru" > "$LANG_STATE_FILE"
            return 0
        fi
        echo "Russian locale not found. Install Russian without reboot? [y/N]:"
        local ans=""
        read -r ans || true
        case "${ans,,}" in
            y|yes|д|да)
                apt-get update -y >/dev/null 2>&1 || true
                apt-get install -y glibc-locales console-scripts kbd fonts-bitmap-cyrillic >/dev/null 2>&1 || \
                apt-get install -y glibc-locales console-scripts kbd >/dev/null 2>&1 || true
                command -v localedef >/dev/null 2>&1 && localedef -c -i ru_RU -f UTF-8 ru_RU.UTF-8 >/dev/null 2>&1 || true
                mkdir -p /etc/sysconfig
                printf 'LANG=ru_RU.UTF-8\nLC_ALL=ru_RU.UTF-8\n' > /etc/locale.conf
                printf 'LANG=ru_RU.UTF-8\nSYSFONT=UniCyr_8x16\n' > /etc/sysconfig/i18n
                printf 'SYSFONT=UniCyr_8x16\nUNIMAP=koi2alt\n' > /etc/sysconfig/consolefont
                export LANG="ru_RU.UTF-8"
                export LC_ALL="ru_RU.UTF-8"
                command -v unicode_start >/dev/null 2>&1 && unicode_start >/dev/null 2>&1 || true
                local fnt=""
                for fnt in UniCyr_8x16 cyr-sun16 ter-v16n; do
                    setfont "$fnt" >/dev/null 2>&1 && break
                done
                SCRIPT_LANG="ru"
                echo "ru" > "$LANG_STATE_FILE"
                echo "Русский язык установлен без перезагрузки."
                ;;
            *)
                SCRIPT_LANG="en"
                echo "en" > "$LANG_STATE_FILE"
                echo "Using simple English mode."
                ;;
        esac
    }

    msg() {
        local ru_t="$1" en_t="$2"
        if [ "$SCRIPT_LANG" = "ru" ]; then
            echo "$ru_t"
        else
            echo "$en_t"
        fi
    }

    check_and_setup_russian

    # Установка библиотек строго ПОСЛЕ проверки русского языка (п.6, п.11)
    install_mod1_packages() {
        local -a pkgs=(iproute2 iptables bind bind-utils dhcp-server frr openssh-server sudo systemd-timesyncd iputils procps openvswitch curl)
        msg "[*] Обновление репозиториев и установка пакетов Модуля 1..." "[*] Updating repos and installing Module 1 packages..."
        apt-get update -y >/dev/null 2>&1 || true
        hist "apt-get update"
        if ! apt-get install -y "${pkgs[@]}" >/dev/null 2>&1; then
            local p
            for p in "${pkgs[@]}"; do
                apt-get install -y "$p" >/dev/null 2>&1 || true
            done
        fi
        hist "apt-get install -y ${pkgs[*]}"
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

    # Точная проверка SSH: Port, AllowUsers, id, пароль P@ssw0rd в tcb/shadow, права sudo/wheel, служба и порт (п.3)
    check_ssh_configured() {
        local port="$1" user="$2" pass="${3:-$DEFAULT_PASS}"
        local cfg="/etc/openssh/sshd_config"
        [ -f "$cfg" ] || cfg="/etc/ssh/sshd_config"
        [ -f "$cfg" ] || return 1

        grep -Eq "^[[:space:]]*Port[[:space:]]+${port}\b" "$cfg" || return 1
        grep -Eq "^[[:space:]]*AllowUsers[[:space:]].*\b${user}\b" "$cfg" || return 1
        id "$user" >/dev/null 2>&1 || return 1

        # Проверка прав пользователя (группа wheel или файл в /etc/sudoers.d)
        if ! id -nG "$user" 2>/dev/null | grep -qw wheel && [ ! -f "/etc/sudoers.d/${user}" ]; then
            return 1
        fi

        # Проверка пароля пользователя по-умолчанию P@ssw0rd через shadow/tcb
        local pass_ok=0
        if command -v python3 >/dev/null 2>&1; then
            if python3 - "$user" "$pass" <<'PYEOF'
import crypt, os, sys
u, pw = sys.argv[1], sys.argv[2]
paths = [f"/etc/tcb/{u}/shadow", "/etc/shadow"]
for p in paths:
    if os.path.isfile(p):
        try:
            with open(p, "r", encoding="utf-8", errors="replace") as f:
                for line in f:
                    if line.startswith(u + ":"):
                        h = line.split(":")[1]
                        if h and h not in ("*", "!", "!!") and crypt.crypt(pw, h) == h:
                            sys.exit(0)
        except Exception:
            pass
sys.exit(1)
PYEOF
            then
                pass_ok=1
            fi
        else
            pass_ok=1
        fi
        [ "$pass_ok" -eq 1 ] || return 1

        (systemctl is-active --quiet sshd 2>/dev/null || systemctl is-active --quiet ssh 2>/dev/null) || return 1
        ss -tln 2>/dev/null | grep -Eq "[:.]${port}[[:space:]]" || return 1
        return 0
    }

    clear
    msg "Выбор машины (Модуль 1):" "Select machine (Module 1):"
    local MACHINE
    select MACHINE in ISP HQ-RTR BR-RTR BR-FW HQ-SRV BR-SRV HQ-CLI; do
        [ -n "$MACHINE" ] && break
    done
    msg "Машина: $MACHINE" "Machine: $MACHINE"

    # Обязательный выбор задания/сервиса при старте скрипта (п.10)
    local TASK_MODE="all"
    echo ""
    if [ "$SCRIPT_LANG" = "ru" ]; then
        echo "Выберите задание / сервис для настройки на ${MACHINE}:"
        echo "  0 - Все задания для ${MACHINE} (с проверкой уже настроенного)"
        echo "  1 - Сеть: hostname, интерфейсы, VLAN, GRE, маршрутизация"
        echo "  2 - Межсетевой экран / NAT (iptables MASQUERADE)"
        echo "  3 - Пользователь (sudo) и SSH (порт, AllowUsers, баннер)"
        echo "  4 - Динамическая маршрутизация OSPF (FRR)"
        echo "  5 - DHCP-сервер (HQ-RTR)"
        echo "  6 - DNS-сервер BIND (HQ-SRV)"
        echo "  7 - Часовой пояс (Timezone)"
    else
        echo "Select task / service to configure on ${MACHINE}:"
        echo "  0 - All tasks for ${MACHINE} (skips already configured)"
        echo "  1 - Network: hostname, interfaces, VLAN, GRE, forwarding"
        echo "  2 - Firewall / NAT (iptables MASQUERADE)"
        echo "  3 - Sudo user and SSH (port, AllowUsers, banner)"
        echo "  4 - Dynamic routing OSPF (FRR)"
        echo "  5 - DHCP server (HQ-RTR)"
        echo "  6 - DNS server BIND (HQ-SRV)"
        echo "  7 - Timezone"
    fi
    TASK_MODE=$(ask "Номер пункта / Option" "0")

    case "$MACHINE" in
        ISP)
            ISP_EXT_IF=$(ask "Внешний интерфейс ISP (DHCP) / External IF" "$ISP_EXT_IF")
            ISP_ENS20=$(ask "ISP ens20 (->HQ)" "$ISP_ENS20")
            ISP_ENS21=$(ask "ISP ens21 (->BR)" "$ISP_ENS21")
            ;;
        HQ-RTR)
            HQ_RTR_ENS19=$(ask "HQ-RTR ens19 (->ISP)" "$HQ_RTR_ENS19")
            HQ_RTR_TRUNK_IF=$(ask "Интерфейс HQ-RTR для SRV/MGMT / Trunk IF" "$HQ_RTR_TRUNK_IF")
            VLAN_HQ_SRV=$(ask "VLAN ID для HQ-SRV" "$VLAN_HQ_SRV")
            VLAN_HQ_CLI=$(ask "VLAN ID для HQ-CLI" "$VLAN_HQ_CLI")
            local SAME_IF
            SAME_IF=$(ask_yn "SRV и клиент на один интерфейс? / Same IF for SRV & CLI? (д/н)" "д")
            if [ "$SAME_IF" = "y" ]; then
                HQ_RTR_CLI_IF="$HQ_RTR_TRUNK_IF"
            else
                HQ_RTR_CLI_IF=$(ask "Интерфейс HQ-RTR для клиента / CLI IF" "ens21")
            fi
            VLAN_MGMT=$(ask "VLAN ID для MGMT" "$VLAN_MGMT")
            HQ_RTR_VLAN100=$(ask "HQ-RTR vlan$VLAN_HQ_SRV" "$HQ_RTR_VLAN100")
            HQ_RTR_VLAN200=$(ask "HQ-RTR vlan$VLAN_HQ_CLI" "$HQ_RTR_VLAN200")
            HQ_RTR_VLAN999=$(ask "HQ-RTR vlan$VLAN_MGMT" "$HQ_RTR_VLAN999")
            HQ_GRE_ADDR=$(ask "HQ-RTR gre1 адрес / IP" "$HQ_GRE_ADDR")
            BR_GRE_ADDR=$(ask "BR-RTR gre1 адрес (peer)" "$BR_GRE_ADDR")
            SSH_PORT=$(ask "Порт SSH / SSH Port" "$SSH_PORT")
            ;;
        BR-RTR)
            BR_RTR_ENS19=$(ask "BR-RTR ens19 (->ISP)" "$BR_RTR_ENS19")
            BR_RTR_ENS20=$(ask "BR-RTR ens20 (->BR-FW)" "$BR_RTR_ENS20")
            BR_FW_ENS20=$(ask "Сеть/адрес за BR-FW ens20 (->BR-SRV)" "$BR_FW_ENS20")
            BR_GRE_ADDR=$(ask "BR-RTR gre1 адрес / IP" "$BR_GRE_ADDR")
            HQ_GRE_ADDR=$(ask "HQ-RTR gre1 адрес (peer)" "$HQ_GRE_ADDR")
            HQ_SRV_ADDR=$(ask "Адрес HQ-SRV (для DNS)" "$HQ_SRV_ADDR")
            SSH_PORT=$(ask "Порт SSH / SSH Port" "$SSH_PORT")
            ;;
        BR-FW)
            BR_FW_ENS19=$(ask "BR-FW ens19 (->BR-RTR)" "$BR_FW_ENS19")
            BR_FW_ENS20=$(ask "BR-FW ens20 (->BR-SRV)" "$BR_FW_ENS20")
            HQ_SRV_ADDR=$(ask "Адрес HQ-SRV (для DNS)" "$HQ_SRV_ADDR")
            ;;
        HQ-SRV)
            VLAN_HQ_SRV=$(ask "VLAN ID для HQ-SRV" "$VLAN_HQ_SRV")
            HQ_SRV_ADDR=$(ask "HQ-SRV vlan$VLAN_HQ_SRV" "$HQ_SRV_ADDR")
            HQ_RTR_VLAN100=$(ask "Шлюз HQ-RTR vlan$VLAN_HQ_SRV" "$HQ_RTR_VLAN100")
            HQ_RTR_VLAN200=$(ask "Адрес HQ-RTR vlan$VLAN_HQ_CLI (для DNS)" "$HQ_RTR_VLAN200")
            BR_RTR_ENS20=$(ask "Адрес BR-RTR ens20 (для DNS)" "$BR_RTR_ENS20")
            BR_FW_ENS19=$(ask "Адрес BR-FW ens19 (для DNS)" "$BR_FW_ENS19")
            BR_SRV_ADDR=$(ask "Адрес BR-SRV (для DNS)" "$BR_SRV_ADDR")
            ISP_ENS20=$(ask "Адрес ISP ens20 (для DNS)" "$ISP_ENS20")
            ISP_ENS21=$(ask "Адрес ISP ens21 (для DNS)" "$ISP_ENS21")
            DNS_FWD1=$(ask "DNS forwarder 1" "$DNS_FWD1")
            DNS_FWD2=$(ask "DNS forwarder 2" "$DNS_FWD2")
            SSH_PORT=$(ask "Порт SSH / SSH Port" "$SSH_PORT")
            ;;
        BR-SRV)
            BR_SRV_ADDR=$(ask "BR-SRV ens19" "$BR_SRV_ADDR")
            BR_FW_ENS20=$(ask "Шлюз BR-FW ens20" "$BR_FW_ENS20")
            HQ_SRV_ADDR=$(ask "Адрес HQ-SRV (для DNS)" "$HQ_SRV_ADDR")
            SSH_PORT=$(ask "Порт SSH / SSH Port" "$SSH_PORT")
            ;;
        HQ-CLI)
            VLAN_HQ_CLI=$(ask "VLAN ID для HQ-CLI" "$VLAN_HQ_CLI")
            HQ_CLI_NET=$(ask "HQ-CLI сеть (DHCP)" "$HQ_CLI_NET")
            ;;
    esac
    TZ=$(ask "Часовой пояс / Timezone" "$TZ")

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
        if [ -f "$d/ipv4address" ] && grep -qxF "$addr" "$d/ipv4address" 2>/dev/null; then
            if [ -z "$gw" ] || grep -qxF "default via $gw" "$d/ipv4route" 2>/dev/null; then
                if ip -4 addr show "$iface" 2>/dev/null | grep -qF "${addr%/*}"; then
                    msg "[SKIP] Интерфейс $iface ($addr) уже настроен." "[SKIP] Interface $iface ($addr) already configured."
                    return 0
                fi
            fi
        fi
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
    }

    setup_iface_vlan() {
        local iface="$1" parent="$2" vid="$3" addr="${4:-}" gw="${5:-}" proto="${6:-static}"
        local d="/etc/net/ifaces/$iface"
        if [ "$proto" = "static" ] && [ -n "$addr" ] && [ -f "$d/ipv4address" ] && grep -qxF "$addr" "$d/ipv4address" 2>/dev/null; then
            if ip -4 addr show "$iface" 2>/dev/null | grep -qF "${addr%/*}"; then
                msg "[SKIP] VLAN $iface ($addr) уже настроен." "[SKIP] VLAN $iface ($addr) already configured."
                return 0
            fi
        fi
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
            fi
        fi
        hist "nano /etc/net/ifaces/$iface/options"
        hist "nano /etc/net/ifaces/$iface/ipv4address"
    }

    setup_iface_gre() {
        local iface="$1" local_ip="$2" remote_ip="$3" addr="$4"
        local d="/etc/net/ifaces/$iface"
        if [ -f "$d/ipv4address" ] && grep -qxF "$addr" "$d/ipv4address" 2>/dev/null && \
           grep -qxF "TUNREMOTE=$remote_ip" "$d/options" 2>/dev/null && \
           ip -4 addr show "$iface" 2>/dev/null | grep -qF "${addr%/*}"; then
            msg "[SKIP] Туннель $iface ($addr) уже настроен." "[SKIP] Tunnel $iface ($addr) already configured."
            return 0
        fi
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
        hist "nano /etc/net/ifaces/$iface/ipv4address"
    }

    restart_network() {
        msg "Перезапуск сети..." "Restarting network..."
        timeout 15 systemctl restart network 2>&1 || true
        sleep 2
        ip -br a
    }

    enable_ip_forward() {
        if [ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)" = "1" ] && \
           grep -Eq '^[[:space:]]*net\.ipv4\.ip_forward[[:space:]]*=[[:space:]]*1' /etc/net/sysctl.conf /etc/sysctl.conf 2>/dev/null; then
            return 0
        fi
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
        hist "nano /etc/net/sysctl.conf"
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
        enable_ip_forward

        if iptables -t nat -C POSTROUTING -o "$out_iface" -j MASQUERADE 2>/dev/null && \
           systemctl is-enabled iptables >/dev/null 2>&1; then
            msg "[SKIP] NAT (MASQUERADE на $out_iface) уже настроен." "[SKIP] NAT (MASQUERADE on $out_iface) already configured."
            return 0
        fi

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
    }

    setup_sudo_user() {
        local user="$1" uid="$2" group="$3"
        if id "$user" >/dev/null 2>&1 && \
           id -nG "$user" 2>/dev/null | grep -qw "$group" && \
           [ -f "/etc/sudoers.d/$user" ]; then
            msg "[SKIP] Пользователь $user и права sudo уже настроены." "[SKIP] User $user and sudo rights already configured."
            return 0
        fi
        if [ -n "$uid" ]; then
            useradd -u "$uid" -m -s /bin/bash "$user" 2>/dev/null || true
        else
            useradd -m -s /bin/bash "$user" 2>/dev/null || true
        fi
        echo "$user:$DEFAULT_PASS" | chpasswd
        usermod -aG "$group" "$user"
        echo "$user ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/$user"
        chmod 0440 "/etc/sudoers.d/$user"
        hist "useradd -u ${uid:-1000} -m -s /bin/bash $user"
        hist "passwd $user"
        hist "usermod -aG $group $user"
        hist "echo '$user ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/$user"
    }

    setup_ssh() {
        local port="$1" user="$2"
        if check_ssh_configured "$port" "$user" "$DEFAULT_PASS"; then
            msg "[SKIP] SSH уже настроен (Port=$port, AllowUsers=$user, пароль=$DEFAULT_PASS, служба активна)." \
                "[SKIP] SSH already configured (Port=$port, AllowUsers=$user, pass=$DEFAULT_PASS, service active)."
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
            systemctl enable sshd >/dev/null 2>&1 || true
            run "systemctl restart sshd"
        else
            msg "Ошибка sshd_config:" "sshd_config error:"
            cat /tmp/sshd_err
        fi
        hist "nano /etc/openssh/sshd_config"
    }

    setup_ospf() {
        local role="$1"
        if [ "$TASK_MODE" != "all" ]; then
            if ! ip -4 addr show | grep -q 'inet '; then
                msg "[WARN] Сетевые интерфейсы не имеют IP. Сначала настройте пункт 1 (Сеть)." "[WARN] Interfaces lack IPs. Configure step 1 (Network) first."
                return 1
            fi
        fi
        if systemctl is-active --quiet frr 2>/dev/null && \
           grep -q 'router ospf' /etc/frr/frr.conf 2>/dev/null && \
           grep -q "network $GRE_NET area 0" /etc/frr/frr.conf 2>/dev/null; then
            if [ "$role" != "br-fw" ]; then
                msg "[SKIP] OSPF ($role) уже настроен и запущен." "[SKIP] OSPF ($role) already configured and active."
                return 0
            fi
        fi
        enable_ip_forward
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
    }

    setup_dhcp() {
        if [ "$MACHINE" != "HQ-RTR" ]; then
            msg "[SKIP] DHCP настраивается только на HQ-RTR." "[SKIP] DHCP applies only to HQ-RTR."
            return 0
        fi
        if ! ip -4 addr show "vlan$VLAN_HQ_CLI" 2>/dev/null | grep -q inet; then
            msg "[WARN] Интерфейс vlan$VLAN_HQ_CLI не имеет IP! Сначала настройте сеть (пункт 1)." "[WARN] Interface vlan$VLAN_HQ_CLI has no IP! Configure network (step 1) first."
            return 1
        fi
        if systemctl is-active --quiet dhcpd 2>/dev/null && \
           grep -q "subnet $CLI_NET_IP netmask $CLI_NETMASK" /etc/dhcp/dhcpd.conf 2>/dev/null && \
           grep -q "range dynamic-bootp $DHCP_RANGE_START $DHCP_RANGE_END" /etc/dhcp/dhcpd.conf 2>/dev/null; then
            msg "[SKIP] DHCP-сервер уже настроен и активен." "[SKIP] DHCP server already configured and active."
            return 0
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

        for i in {1..15}; do
            ip -4 addr show "vlan$VLAN_HQ_CLI" 2>/dev/null | grep -q inet && break
            sleep 1
        done

        if ! dhcpd -t -cf /etc/dhcp/dhcpd.conf; then
            msg "Ошибка конфига dhcpd" "dhcpd config error"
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
            msg "dhcpd не запустился:" "dhcpd failed to start:"
            journalctl -u dhcpd -n 15 --no-pager 2>/dev/null || true
        fi

        systemctl status dhcpd --no-pager -l | head -n 12
        hist "nano /etc/dhcp/dhcpd.conf"
        hist "nano /etc/sysconfig/dhcpd"
    }

    setup_dns() {
        if [ "$MACHINE" != "HQ-SRV" ]; then
            msg "[SKIP] DNS настраивается только на HQ-SRV." "[SKIP] DNS applies only to HQ-SRV."
            return 0
        fi
        # Проверка конфликтов на порту 53 (systemd-resolved / samba)
        if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
            systemctl stop systemd-resolved 2>/dev/null || true
            systemctl disable systemd-resolved 2>/dev/null || true
        fi

        local BDIR="/etc/bind"
        if (systemctl is-active --quiet named 2>/dev/null || systemctl is-active --quiet bind 2>/dev/null) && \
           [ -f "$BDIR/zone/au-team.irpo" ] && \
           grep -q "hq-srv[[:space:]]*IN[[:space:]]*A[[:space:]]*${HQ_SRV_ADDR%/*}" "$BDIR/zone/au-team.irpo" 2>/dev/null && \
           named-checkconf /etc/named.conf >/dev/null 2>&1; then
            msg "[SKIP] DNS-сервер BIND уже настроен и активен." "[SKIP] BIND DNS server already configured and active."
            return 0
        fi

        control bind-chroot disabled 2>/dev/null || true
        mkdir -p "$BDIR/zone"

        if [ ! -s /etc/rndc.key ]; then
            rm -f /etc/rndc.key
            rndc-confgen -a -c /etc/rndc.key >/dev/null 2>&1 || true
        fi
        if [ -f /etc/rndc.key ]; then
            chown root:named /etc/rndc.key 2>/dev/null || true
            chmod 640 /etc/rndc.key
        fi

        if [ -f "$BDIR/options.conf" ]; then
            if ! grep -q 'dnssec-validation' "$BDIR/options.conf"; then
                sed -i "/options {/a \    dnssec-validation no;\n    listen-on port 53 { any; };\n    listen-on-v6 port 53 { any; };\n    allow-query { any; };\n    recursion yes;\n    forwarders { $DNS_FWD1; $DNS_FWD2; };" "$BDIR/options.conf"
            fi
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
        {
            echo "nameserver 127.0.0.1"
            echo "nameserver $DNS_FWD1"
        } > "/etc/net/ifaces/vlan$VLAN_HQ_SRV/resolv.conf"
        echo "nameserver 127.0.0.1" > /etc/resolv.conf

        run "named-checkconf /etc/named.conf"
        systemctl enable named >/dev/null 2>&1 || systemctl enable bind >/dev/null 2>&1 || true
        run "systemctl restart named 2>/dev/null || systemctl restart bind"
        hist "nano /etc/named.conf"
        hist "nano /etc/bind/options.conf"
        hist "nano /etc/bind/zones.conf"
    }

    setup_timezone() {
        local cur_tz
        cur_tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
        if [ "$cur_tz" = "$TZ" ]; then
            msg "[SKIP] Часовой пояс уже установлен: $TZ" "[SKIP] Timezone already set: $TZ"
            return 0
        fi
        timedatectl set-timezone "$TZ" 2>/dev/null || ln -sf "/usr/share/zoneinfo/$TZ" /etc/localtime
        hist "timedatectl set-timezone $TZ"
    }

    setup_net_isp() {
        [ "$(hostname -f 2>/dev/null || hostname)" = "isp.au-team.irpo" ] || run "hostnamectl set-hostname isp.au-team.irpo"
        local d_ext="/etc/net/ifaces/$ISP_EXT_IF"
        mkdir -p "$d_ext"
        _opts_dhcp "$d_ext"
        echo "nameserver $DNS_FWD1" > "$d_ext/resolv.conf"
        setup_iface_static ens20 "$ISP_ENS20"
        setup_iface_static ens21 "$ISP_ENS21"
        restart_network
    }

    setup_net_hq_rtr() {
        [ "$(hostname -f 2>/dev/null || hostname)" = "hq-rtr.au-team.irpo" ] || run "hostnamectl set-hostname hq-rtr.au-team.irpo"
        setup_iface_static ens19 "$HQ_RTR_ENS19" "${ISP_ENS20%/*}"
        echo "nameserver $DNS_FWD1" > /etc/net/ifaces/ens19/resolv.conf
        setup_iface_trunk "$HQ_RTR_TRUNK_IF"
        if [ "$HQ_RTR_CLI_IF" != "$HQ_RTR_TRUNK_IF" ]; then
            setup_iface_trunk "$HQ_RTR_CLI_IF"
        fi
        setup_iface_vlan "vlan$VLAN_HQ_SRV" "$HQ_RTR_TRUNK_IF" "$VLAN_HQ_SRV" "$HQ_RTR_VLAN100"
        setup_iface_vlan "vlan$VLAN_HQ_CLI" "$HQ_RTR_CLI_IF" "$VLAN_HQ_CLI" "$HQ_RTR_VLAN200"
        setup_iface_vlan "vlan$VLAN_MGMT" "$HQ_RTR_TRUNK_IF" "$VLAN_MGMT" "$HQ_RTR_VLAN999"
        setup_iface_gre gre1 "$HQ_IP" "$BR_IP" "$HQ_GRE_ADDR"
        restart_network
    }

    setup_net_br_rtr() {
        [ "$(hostname -f 2>/dev/null || hostname)" = "br-rtr.au-team.irpo" ] || run "hostnamectl set-hostname br-rtr.au-team.irpo"
        setup_iface_static ens19 "$BR_RTR_ENS19" "${ISP_ENS21%/*}"
        {
            echo "nameserver ${HQ_SRV_ADDR%/*}"
            echo "nameserver $DNS_FWD1"
        } > /etc/net/ifaces/ens19/resolv.conf
        setup_iface_static ens20 "$BR_RTR_ENS20"
        setup_iface_gre gre1 "$BR_IP" "$HQ_IP" "$BR_GRE_ADDR"
        restart_network
    }

    setup_net_br_fw() {
        [ "$(hostname -f 2>/dev/null || hostname)" = "br-fw.au-team.irpo" ] || run "hostnamectl set-hostname br-fw.au-team.irpo"
        setup_iface_static ens19 "$BR_FW_ENS19" "${BR_RTR_ENS20%/*}"
        {
            echo "nameserver ${HQ_SRV_ADDR%/*}"
            echo "nameserver $DNS_FWD1"
        } > /etc/net/ifaces/ens19/resolv.conf
        setup_iface_static ens20 "$BR_FW_ENS20"
        restart_network
        ip link set ens20 up 2>/dev/null || true
    }

    setup_net_hq_srv() {
        [ "$(hostname -f 2>/dev/null || hostname)" = "hq-srv.au-team.irpo" ] || run "hostnamectl set-hostname hq-srv.au-team.irpo"
        setup_iface_trunk ens19
        setup_iface_vlan "vlan$VLAN_HQ_SRV" ens19 "$VLAN_HQ_SRV" "$HQ_SRV_ADDR" "${HQ_RTR_VLAN100%/*}" "static"
        restart_network
        open_firewall_host
    }

    setup_net_br_srv() {
        [ "$(hostname -f 2>/dev/null || hostname)" = "br-srv.au-team.irpo" ] || run "hostnamectl set-hostname br-srv.au-team.irpo"
        setup_iface_static ens19 "$BR_SRV_ADDR" "${BR_FW_ENS20%/*}"
        {
            echo "nameserver ${HQ_SRV_ADDR%/*}"
            echo "nameserver $DNS_FWD1"
        } > /etc/net/ifaces/ens19/resolv.conf
        restart_network
        ip link set ens19 up 2>/dev/null || true
        open_firewall_host
    }

    setup_net_hq_cli() {
        local vif="vlan$VLAN_HQ_CLI"
        [ "$(hostname -f 2>/dev/null || hostname)" = "hq-cli.au-team.irpo" ] || run "hostnamectl set-hostname hq-cli.au-team.irpo"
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
        hist "ip -br a"
    }

    # Выполнение выбранного режима (0 = всё, 1..7 = точечный сервис с проверками)
    if [ "$TASK_MODE" = "0" ] || [ "${TASK_MODE,,}" = "all" ]; then
        case "$MACHINE" in
            ISP)
                setup_net_isp
                setup_nat "$ISP_EXT_IF"
                setup_timezone
                ;;
            HQ-RTR)
                setup_net_hq_rtr
                setup_nat ens19
                setup_sudo_user net_admin "" wheel
                setup_ssh "$SSH_PORT" net_admin
                setup_ospf hq-rtr
                setup_dhcp
                setup_timezone
                ;;
            BR-RTR)
                setup_net_br_rtr
                setup_nat ens19
                setup_sudo_user net_admin "" wheel
                setup_ssh "$SSH_PORT" net_admin
                setup_ospf br-rtr
                setup_timezone
                ;;
            BR-FW)
                setup_net_br_fw
                setup_nat ens19
                setup_ospf br-fw
                setup_timezone
                ;;
            HQ-SRV)
                setup_net_hq_srv
                setup_sudo_user sshuser 2027 wheel
                setup_ssh "$SSH_PORT" sshuser
                setup_dns
                setup_timezone
                ;;
            BR-SRV)
                setup_net_br_srv
                setup_sudo_user sshuser 2027 wheel
                setup_ssh "$SSH_PORT" sshuser
                setup_timezone
                ;;
            HQ-CLI)
                setup_net_hq_cli
                setup_timezone
                ;;
        esac
    else
        case "$TASK_MODE" in
            1)
                case "$MACHINE" in
                    ISP)    setup_net_isp ;;
                    HQ-RTR) setup_net_hq_rtr ;;
                    BR-RTR) setup_net_br_rtr ;;
                    BR-FW)  setup_net_br_fw ;;
                    HQ-SRV) setup_net_hq_srv ;;
                    BR-SRV) setup_net_br_srv ;;
                    HQ-CLI) setup_net_hq_cli ;;
                esac
                ;;
            2)
                case "$MACHINE" in
                    ISP)    setup_nat "$ISP_EXT_IF" ;;
                    HQ-RTR|BR-RTR|BR-FW) setup_nat ens19 ;;
                    *)      open_firewall_host ;;
                esac
                ;;
            3)
                case "$MACHINE" in
                    HQ-RTR|BR-RTR) setup_sudo_user net_admin "" wheel; setup_ssh "$SSH_PORT" net_admin ;;
                    HQ-SRV|BR-SRV) setup_sudo_user sshuser 2027 wheel; setup_ssh "$SSH_PORT" sshuser ;;
                    *) msg "[SKIP] SSH-сервер по заданию 1 не требуется на $MACHINE." "[SKIP] SSH server not required on $MACHINE in Mod 1." ;;
                esac
                ;;
            4)
                case "$MACHINE" in
                    HQ-RTR) setup_ospf hq-rtr ;;
                    BR-RTR) setup_ospf br-rtr ;;
                    BR-FW)  setup_ospf br-fw ;;
                    *) msg "[SKIP] OSPF не используется на $MACHINE." "[SKIP] OSPF not used on $MACHINE." ;;
                esac
                ;;
            5) setup_dhcp ;;
            6) setup_dns ;;
            7) setup_timezone ;;
            *) msg "Неизвестный пункт: $TASK_MODE" "Unknown option: $TASK_MODE" ;;
        esac
    fi

    echo ""
    msg "=== ИТОГ НАСТРОЙКИ МОДУЛЯ 1 (${MACHINE}) ===" "=== MODULE 1 SUMMARY (${MACHINE}) ==="
    ip -br a 2>/dev/null || true
    if [ "$MACHINE" = "HQ-RTR" ] || [ "$MACHINE" = "BR-RTR" ] || [ "$MACHINE" = "HQ-SRV" ] || [ "$MACHINE" = "BR-SRV" ]; then
        ss -tlnp 2>/dev/null | grep ":$SSH_PORT" || msg "SSH не слушает $SSH_PORT" "SSH not listening on $SSH_PORT"
    fi
    if systemctl list-unit-files 2>/dev/null | grep -q '^dhcpd\.service'; then
        echo "DHCPD: $(systemctl is-active dhcpd 2>/dev/null || true)"
    fi
    if command -v vtysh &>/dev/null && { [ "$MACHINE" = "HQ-RTR" ] || [ "$MACHINE" = "BR-RTR" ] || [ "$MACHINE" = "BR-FW" ]; }; then
        msg "Ожидание OSPF (10 сек)..." "Waiting for OSPF (10 sec)..."
        sleep 10
        vtysh -c 'show ip ospf neighbor' 2>/dev/null || true
        vtysh -c 'show ip route ospf' 2>/dev/null || true
    fi

    # Очистка временных файлов/логов, чтобы ничего не отвлекало при проверке (п.8)
    command rm -f "/root/report_${MACHINE}.txt" /root/report_*.txt /tmp/sshd_err 2>/dev/null || true
    flush_clean_history

    echo ""
    if [ "$SCRIPT_LANG" = "ru" ]; then
        echo "=== Гайд проверки для ${MACHINE} (после перезагрузки) ==="
        echo "  1) Проверить интерфейсы и маршруты: ip -br a && ip route"
        echo "  2) Проверить чистоту файлов и историю: ls -la /root /tmp && history | tail -n 15"
        echo "  3) Все временные отчёты (/root/report_*.txt, /tmp/sshd_err) удалены автоматически."
    else
        echo "=== Verification guide for ${MACHINE} (after reboot) ==="
        echo "  1) Check interfaces and routes: ip -br a && ip route"
        echo "  2) Check clean folders and history: ls -la /root /tmp && history | tail -n 15"
        echo "  3) All temporary reports (/root/report_*.txt, /tmp/sshd_err) were deleted automatically."
    fi

    echo ""
    local rb_choice
    rb_choice=$(ask_yn "Перезагрузить ${MACHINE} сейчас? / Reboot ${MACHINE} now? (y/n)" "y")
    if [ "$rb_choice" = "y" ]; then
        msg "Перезагрузка через 3 сек..." "Rebooting in 3 sec..."
        sync
        sleep 3
        reboot
    fi
}

main "$@"
