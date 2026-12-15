#!/bin/bash

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "Use source <(curl -sL clck.ru/3X7bsN)"
    exit 1
fi

DOMAIN_NAME="au-team.irpo"
ADMIN_USER="sshuser"
ADMIN_PASS="P@ssw0rd123"

# Параметры топологии по умолчанию
ISP_WAN_IF="ens19"
ISP_HQ_IF="ens20"
ISP_BR_IF="ens21"
ISP_HQ_IP="172.16.1.1/28"
ISP_BR_IP="172.16.2.1/28"

HQ_RTR_WAN_IF="ens19"
HQ_RTR_WAN_IP="172.16.1.2/28"
HQ_RTR_GW="172.16.1.1"
HQ_RTR_TRUNK_IF="ens20"
HQ_RTR_CLI_IF="ens20"
VLAN_SRV_ID="100"
VLAN_CLI_ID="200"
VLAN_MGMT_ID="999"
HQ_VLAN100_IP="192.168.100.1/27"
HQ_VLAN200_IP="192.168.200.1/28"
HQ_VLAN999_IP="192.168.99.1/29"
HQ_GRE_IP="10.10.10.1/30"
BR_GRE_IP="10.10.10.2/30"

BR_RTR_WAN_IF="ens19"
BR_RTR_WAN_IP="172.16.2.2/28"
BR_RTR_GW="172.16.2.1"
BR_RTR_LAN_IF="ens20"
BR_RTR_LAN_IP="192.168.10.1/28"

HQ_SRV_IF="ens19"
HQ_SRV_IP="192.168.100.2/27"
HQ_SRV_GW="192.168.100.1"

BR_SRV_IF="ens19"
BR_SRV_IP="192.168.10.2/28"
BR_SRV_GW="192.168.10.1"

SSH_PORT="2027"
TZ_NAME="Europe/Moscow"

detect_role_mod1() {
    local hn
    hn=$(hostname -s 2>/dev/null | tr '[:lower:]' '[:upper:]')
    case "$hn" in
        ISP|HQ-RTR|BR-RTR|BR-FW|HQ-SRV|BR-SRV|HQ-CLI)
            echo "$hn"
            return 0
            ;;
    esac

    local ips
    ips=$(ip -4 -o addr show 2>/dev/null | awk '{print $4}')
    if echo "$ips" | grep -q "172.16.1.1/" && echo "$ips" | grep -q "172.16.2.1/"; then
        echo "ISP"
        return 0
    elif echo "$ips" | grep -q "172.16.1.2/"; then
        echo "HQ-RTR"
        return 0
    elif echo "$ips" | grep -q "172.16.2.2/"; then
        echo "BR-RTR"
        return 0
    elif echo "$ips" | grep -q "192.168.100.2/"; then
        echo "HQ-SRV"
        return 0
    elif echo "$ips" | grep -q "192.168.10.2/"; then
        echo "BR-SRV"
        return 0
    fi

    echo ""
}

choose_role_mod1() {
    local detected
    detected=$(detect_role_mod1)
    if [[ -n "${detected}" ]]; then
        echo "[*] Автоматически определена роль машины: ${detected}" >&2
        local confirm=""
        read -r -p "Продолжить для ${detected}? (y/n) [y]: " confirm
        confirm="${confirm:-y}"
        if [[ "${confirm,,}" == "y" || "${confirm,,}" == "д" ]]; then
            echo "${detected}"
            return 0
        fi
    fi

    echo "Выберите роль текущей машины для настройки Модуля 1:" >&2
    echo "  1) ISP" >&2
    echo "  2) HQ-RTR" >&2
    echo "  3) BR-RTR" >&2
    echo "  4) BR-FW" >&2
    echo "  5) HQ-SRV" >&2
    echo "  6) BR-SRV" >&2
    echo "  7) HQ-CLI" >&2
    local r_choice=""
    read -r -p "Номер или имя роли [1]: " r_choice
    r_choice=$(echo "${r_choice:-1}" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
    case "${r_choice}" in
        1|ISP)    echo "ISP" ;;
        2|HQ-RTR) echo "HQ-RTR" ;;
        3|BR-RTR) echo "BR-RTR" ;;
        4|BR-FW)  echo "BR-FW" ;;
        5|HQ-SRV) echo "HQ-SRV" ;;
        6|BR-SRV) echo "BR-SRV" ;;
        7|HQ-CLI) echo "HQ-CLI" ;;
        *)        echo "ISP" ;;
    esac
}

enable_ip_forwarding() {
    mkdir -p /etc/sysctl.d
    cat << 'EOF' > /etc/sysctl.d/99-router-forward.conf
net.ipv4.ip_forward = 1
net.ipv4.conf.all.rp_filter = 0
net.ipv4.conf.default.rp_filter = 0
EOF
    if [[ -f /etc/net/sysctl.conf ]]; then
        sed -i 's/^net.ipv4.ip_forward.*/net.ipv4.ip_forward = 1/' /etc/net/sysctl.conf
        grep -q '^net.ipv4.ip_forward' /etc/net/sysctl.conf || echo 'net.ipv4.ip_forward = 1' >> /etc/net/sysctl.conf
    fi
    sysctl -p /etc/sysctl.d/99-router-forward.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 >/dev/null
}

configure_timezone_and_user() {
    local target_host="$1"
    hostnamectl set-hostname "${target_host,,}.${DOMAIN_NAME}" 2>/dev/null || hostname "${target_host,,}.${DOMAIN_NAME}"
    echo "${target_host,,}.${DOMAIN_NAME}" > /etc/hostname

    if command -v timedatectl >/dev/null 2>&1; then
        timedatectl set-timezone "${TZ_NAME}" 2>/dev/null || true
    fi
    ln -sf "/usr/share/zoneinfo/${TZ_NAME}" /etc/localtime

    if ! id "${ADMIN_USER}" >/dev/null 2>&1; then
        useradd -m -s /bin/bash "${ADMIN_USER}"
        echo "${ADMIN_USER}:${ADMIN_PASS}" | chpasswd
    fi
    usermod -aG wheel "${ADMIN_USER}" 2>/dev/null || true
    mkdir -p /etc/sudoers.d
    echo "${ADMIN_USER} ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/${ADMIN_USER}"
    chmod 440 "/etc/sudoers.d/${ADMIN_USER}"
}

configure_ssh() {
    echo "[*] Настройка SSH (порт ${SSH_PORT}, AllowUsers ${ADMIN_USER}, баннер)..."
    if ! rpm -q openssh-server >/dev/null 2>&1; then
        apt-get update -y >/dev/null 2>&1 && apt-get install -y openssh-server >/dev/null 2>&1 || true
    fi

    cat << 'EOF' > /etc/ssh/banner
******************************************************************
*  Authorized access only. All activity is monitored and logged. *
******************************************************************
EOF

    local sshd_cfg="/etc/openssh/sshd_config"
    [[ -f /etc/ssh/sshd_config ]] && sshd_cfg="/etc/ssh/sshd_config"

    cp -f "${sshd_cfg}" "${sshd_cfg}.bak" 2>/dev/null || true
    sed -i -E '/^(Port|PermitRootLogin|PasswordAuthentication|AllowUsers|Banner|MaxAuthTries)/d' "${sshd_cfg}"
    cat << EOF >> "${sshd_cfg}"

Port ${SSH_PORT}
PermitRootLogin no
PasswordAuthentication yes
MaxAuthTries 3
AllowUsers ${ADMIN_USER}
Banner /etc/ssh/banner
EOF

    systemctl enable --now sshd 2>/dev/null || service sshd restart 2>/dev/null || true
    systemctl restart sshd 2>/dev/null || true
}

etcnet_write_static_iface() {
    local iface="$1"
    local ip_cidr="$2"
    local gw="${3:-}"
    local dns="${4:-}"

    mkdir -p "/etc/net/ifaces/${iface}"
    cat << EOF > "/etc/net/ifaces/${iface}/options"
TYPE=eth
BOOTPROTO=static
ONBOOT=yes
DISABLED=no
EOF
    echo "${ip_cidr}" > "/etc/net/ifaces/${iface}/ipv4address"

    if [[ -n "${gw}" ]]; then
        echo "default via ${gw}" > "/etc/net/ifaces/${iface}/ipv4route"
    else
        rm -f "/etc/net/ifaces/${iface}/ipv4route"
    fi

    if [[ -n "${dns}" ]]; then
        echo "nameserver ${dns}" > "/etc/net/ifaces/${iface}/resolv.conf"
        echo "search ${DOMAIN_NAME}" >> "/etc/net/ifaces/${iface}/resolv.conf"
    fi
}

etcnet_write_raw_trunk() {
    local iface="$1"
    mkdir -p "/etc/net/ifaces/${iface}"
    cat << EOF > "/etc/net/ifaces/${iface}/options"
TYPE=eth
BOOTPROTO=static
ONBOOT=yes
DISABLED=no
EOF
    rm -f "/etc/net/ifaces/${iface}/ipv4address" "/etc/net/ifaces/${iface}/ipv4route"
}

etcnet_write_vlan_iface() {
    local parent_if="$1"
    local vid="$2"
    local ip_cidr="$3"
    local vlan_name="vlan${vid}"

    mkdir -p "/etc/net/ifaces/${vlan_name}"
    cat << EOF > "/etc/net/ifaces/${vlan_name}/options"
TYPE=vlan
HOST=${parent_if}
VID=${vid}
BOOTPROTO=static
ONBOOT=yes
DISABLED=no
EOF
    echo "${ip_cidr}" > "/etc/net/ifaces/${vlan_name}/ipv4address"
}

etcnet_write_gre_iface() {
    local tun_name="$1"
    local local_ip="$2"
    local remote_ip="$3"
    local tun_ip_cidr="$4"

    mkdir -p "/etc/net/ifaces/${tun_name}"
    cat << EOF > "/etc/net/ifaces/${tun_name}/options"
TYPE=iptun
TUNTYPE=gre
TUNLOCAL=${local_ip}
TUNREMOTE=${remote_ip}
TUNTTL=64
TUNMTU=1476
BOOTPROTO=static
ONBOOT=yes
DISABLED=no
EOF
    echo "${tun_ip_cidr}" > "/etc/net/ifaces/${tun_name}/ipv4address"
}

configure_isp() {
    echo "[*] Настройка ISP..."
    configure_timezone_and_user "isp"

    mkdir -p "/etc/net/ifaces/${ISP_WAN_IF}"
    cat << 'EOF' > "/etc/net/ifaces/${ISP_WAN_IF}/options"
TYPE=eth
BOOTPROTO=dhcp
ONBOOT=yes
DISABLED=no
EOF

    etcnet_write_static_iface "${ISP_HQ_IF}" "${ISP_HQ_IP}"
    etcnet_write_static_iface "${ISP_BR_IF}" "${ISP_BR_IP}"

    enable_ip_forwarding
    systemctl restart network 2>/dev/null || service network restart

    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y iptables >/dev/null 2>&1 || true

    iptables -F
    iptables -t nat -F
    iptables -P INPUT ACCEPT
    iptables -P FORWARD ACCEPT
    iptables -P OUTPUT ACCEPT
    iptables -t nat -A POSTROUTING -o "${ISP_WAN_IF}" -j MASQUERADE

    mkdir -p /etc/sysconfig
    iptables-save > /etc/sysconfig/iptables
    systemctl enable --now iptables 2>/dev/null || true

    configure_ssh
    echo "[OK] ISP настроен."
}

configure_hq_rtr_network() {
    echo "[*] Настройка сети, VLAN и GRE на HQ-RTR..."
    configure_timezone_and_user "hq-rtr"
    modprobe 8021q 2>/dev/null || true
    modprobe ip_gre 2>/dev/null || true
    mkdir -p /etc/modules-load.d
    printf "8021q\nip_gre\n" > /etc/modules-load.d/net-tunnels.conf

    etcnet_write_static_iface "${HQ_RTR_WAN_IF}" "${HQ_RTR_WAN_IP}" "${HQ_RTR_GW}" "77.88.8.8"
    etcnet_write_raw_trunk "${HQ_RTR_TRUNK_IF}"
    if [[ "${HQ_RTR_CLI_IF}" != "${HQ_RTR_TRUNK_IF}" ]]; then
        etcnet_write_raw_trunk "${HQ_RTR_CLI_IF}"
    fi

    etcnet_write_vlan_iface "${HQ_RTR_TRUNK_IF}" "${VLAN_SRV_ID}" "${HQ_VLAN100_IP}"
    etcnet_write_vlan_iface "${HQ_RTR_CLI_IF}" "${VLAN_CLI_ID}" "${HQ_VLAN200_IP}"
    etcnet_write_vlan_iface "${HQ_RTR_TRUNK_IF}" "${VLAN_MGMT_ID}" "${HQ_VLAN999_IP}"

    local hq_wan_no_mask="${HQ_RTR_WAN_IP%/*}"
    local br_wan_no_mask="${BR_RTR_WAN_IP%/*}"
    etcnet_write_gre_iface "gre1" "${hq_wan_no_mask}" "${br_wan_no_mask}" "${HQ_GRE_IP}"

    enable_ip_forwarding
    systemctl restart network 2>/dev/null || service network restart
    sleep 2
    echo "[OK] Интерфейсы VLAN и GRE1 подняты на HQ-RTR."
}

configure_hq_rtr_firewall() {
    echo "[*] Настройка NAT и межсетевого экрана на HQ-RTR..."
    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y iptables >/dev/null 2>&1 || true

    iptables -F
    iptables -t nat -F
    iptables -P INPUT ACCEPT
    iptables -P FORWARD ACCEPT
    iptables -P OUTPUT ACCEPT

    iptables -A INPUT -p icmp -j ACCEPT
    iptables -A INPUT -p gre -j ACCEPT
    iptables -A INPUT -p ospf -j ACCEPT
    iptables -t nat -A POSTROUTING -o "${HQ_RTR_WAN_IF}" -j MASQUERADE

    mkdir -p /etc/sysconfig
    iptables-save > /etc/sysconfig/iptables
    systemctl enable --now iptables 2>/dev/null || true
    echo "[OK] NAT (MASQUERADE) настроен на HQ-RTR."
}

configure_hq_rtr_ospf() {
    echo "[*] Настройка OSPF (FRR) на HQ-RTR..."
    if ! ip link show gre1 >/dev/null 2>&1; then
        configure_hq_rtr_network
    fi

    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y frr >/dev/null 2>&1 || true

    if [[ -f /etc/frr/daemons ]]; then
        sed -i 's/^ospfd=.*/ospfd=yes/' /etc/frr/daemons
    fi

    cat << 'EOF' > /etc/frr/frr.conf
frr defaults traditional
hostname hq-rtr
log syslog informational
service integrated-vtysh-config
!
interface gre1
 ip ospf network point-to-point
 ip ospf hello-interval 10
 ip ospf dead-interval 40
!
router ospf
 ospf router-id 1.1.1.1
 passive-interface default
 no passive-interface gre1
 network 10.10.10.0/30 area 0
 network 192.168.100.0/27 area 0
 network 192.168.200.0/28 area 0
 network 192.168.99.0/29 area 0
!
line vty
!
EOF
    chown frr:frr /etc/frr/frr.conf 2>/dev/null || true
    chmod 640 /etc/frr/frr.conf 2>/dev/null || true
    systemctl enable --now frr
    systemctl restart frr
    echo "[OK] OSPF (FRR) запущен на HQ-RTR."
}

configure_hq_rtr_dhcp() {
    echo "[*] Настройка DHCP-сервера на HQ-RTR..."
    local vlan_cli_name="vlan${VLAN_CLI_ID}"
    if ! ip -4 addr show "${vlan_cli_name}" 2>/dev/null | grep -q "inet "; then
        echo "[WARN] Интерфейс ${vlan_cli_name} не имеет IP! Автоматически поднимаем сеть..."
        configure_hq_rtr_network
    fi

    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y dhcp-server >/dev/null 2>&1 || true

    if [[ -f /etc/sysconfig/dhcpd ]]; then
        cat << EOF > /etc/sysconfig/dhcpd
DHCPDARGS="${vlan_cli_name}"
EOF
    fi

    cat << EOF > /etc/dhcp/dhcpd.conf
ddns-update-style none;
default-lease-time 3600;
max-lease-time 7200;
authoritative;

subnet 192.168.200.0 netmask 255.255.255.240 {
    range 192.168.200.2 192.168.200.14;
    option routers 192.168.200.1;
    option subnet-mask 255.255.255.240;
    option domain-name "${DOMAIN_NAME}";
    option domain-name-servers 192.168.100.2;
}
EOF

    systemctl enable --now dhcpd
    systemctl restart dhcpd
    if systemctl is-active --quiet dhcpd; then
        echo "[OK] DHCPD успешно запущен на ${vlan_cli_name}."
    else
        echo "[ERROR] DHCPD не запустился! Проверьте journalctl -u dhcpd."
    fi
}

configure_br_rtr_or_fw() {
    local role="$1"
    echo "[*] Настройка ${role}..."
    configure_timezone_and_user "${role,,}"
    modprobe ip_gre 2>/dev/null || true
    mkdir -p /etc/modules-load.d
    echo "ip_gre" > /etc/modules-load.d/gre.conf

    etcnet_write_static_iface "${BR_RTR_WAN_IF}" "${BR_RTR_WAN_IP}" "${BR_RTR_GW}" "77.88.8.8"
    etcnet_write_static_iface "${BR_RTR_LAN_IF}" "${BR_RTR_LAN_IP}"

    local hq_wan_no_mask="${HQ_RTR_WAN_IP%/*}"
    local br_wan_no_mask="${BR_RTR_WAN_IP%/*}"
    etcnet_write_gre_iface "gre1" "${br_wan_no_mask}" "${hq_wan_no_mask}" "${BR_GRE_IP}"

    enable_ip_forwarding
    systemctl restart network 2>/dev/null || service network restart
    sleep 2

    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y iptables frr >/dev/null 2>&1 || true

    iptables -F
    iptables -t nat -F
    iptables -P INPUT ACCEPT
    iptables -P FORWARD ACCEPT
    iptables -P OUTPUT ACCEPT

    # Обязательно разрешаем ICMP, GRE (proto 47) и OSPF (proto 89), чтобы ISP видел BR-FW/BR-RTR и работал туннель
    iptables -A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
    iptables -A INPUT -i lo -j ACCEPT
    iptables -A INPUT -p icmp -j ACCEPT
    iptables -A INPUT -p gre -j ACCEPT
    iptables -A INPUT -p ospf -j ACCEPT
    iptables -A FORWARD -m state --state ESTABLISHED,RELATED -j ACCEPT
    iptables -A FORWARD -p icmp -j ACCEPT
    iptables -A FORWARD -s 192.168.10.0/28 -j ACCEPT
    iptables -A FORWARD -s 192.168.100.0/27 -j ACCEPT
    iptables -A FORWARD -s 192.168.200.0/28 -j ACCEPT
    iptables -t nat -A POSTROUTING -o "${BR_RTR_WAN_IF}" -j MASQUERADE

    mkdir -p /etc/sysconfig
    iptables-save > /etc/sysconfig/iptables
    systemctl enable --now iptables 2>/dev/null || true

    if [[ -f /etc/frr/daemons ]]; then
        sed -i 's/^ospfd=.*/ospfd=yes/' /etc/frr/daemons
    fi

    cat << 'EOF' > /etc/frr/frr.conf
frr defaults traditional
hostname br-rtr
log syslog informational
service integrated-vtysh-config
!
interface gre1
 ip ospf network point-to-point
 ip ospf hello-interval 10
 ip ospf dead-interval 40
!
router ospf
 ospf router-id 2.2.2.2
 passive-interface default
 no passive-interface gre1
 network 10.10.10.0/30 area 0
 network 192.168.10.0/28 area 0
!
line vty
!
EOF
    chown frr:frr /etc/frr/frr.conf 2>/dev/null || true
    chmod 640 /etc/frr/frr.conf 2>/dev/null || true
    systemctl enable --now frr
    systemctl restart frr

    configure_ssh
    echo "[OK] ${role} настроен (ICMP/GRE/OSPF разрешены, туннель и маршрутизация активны)."
}

configure_hq_srv_dns() {
    echo "[*] Настройка сети и DNS-сервера BIND на HQ-SRV..."
    configure_timezone_and_user "hq-srv"
    etcnet_write_static_iface "${HQ_SRV_IF}" "${HQ_SRV_IP}" "${HQ_SRV_GW}" "77.88.8.8"
    systemctl restart network 2>/dev/null || service network restart
    sleep 2

    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y bind bind-utils >/dev/null 2>&1 || true

    local bind_dir="/etc/bind"
    local zone_dir="/etc/bind/zone"
    if [[ -d /var/lib/bind/etc/bind ]]; then
        bind_dir="/var/lib/bind/etc/bind"
        zone_dir="/var/lib/bind/zone"
    fi
    mkdir -p "${bind_dir}" "${zone_dir}"

    cat << EOF > "${bind_dir}/options.conf"
options {
    version "unknown";
    directory "${zone_dir}";
    pid-file "/var/run/named/named.pid";
    dump-file "/var/run/named/named_dump.db";
    statistics-file "/var/run/named/named.stats";

    listen-on { 127.0.0.1; 192.168.100.2; };
    listen-on-v6 { none; };

    allow-query { any; };
    allow-recursion { 127.0.0.1; 192.168.0.0/16; 10.10.10.0/30; };
    forwarders { 77.88.8.8; 8.8.8.8; };
    dnssec-validation no;
};
EOF

    cat << EOF > "${bind_dir}/local.conf"
zone "${DOMAIN_NAME}" {
    type master;
    file "${zone_dir}/db.${DOMAIN_NAME}";
};

zone "100.168.192.in-addr.arpa" {
    type master;
    file "${zone_dir}/db.192.168.100";
};

zone "200.168.192.in-addr.arpa" {
    type master;
    file "${zone_dir}/db.192.168.200";
};

zone "10.168.192.in-addr.arpa" {
    type master;
    file "${zone_dir}/db.192.168.10";
};
EOF

    cat << EOF > "${zone_dir}/db.${DOMAIN_NAME}"
\$TTL 86400
@   IN  SOA hq-srv.${DOMAIN_NAME}. root.${DOMAIN_NAME}. (
        2026121501 ; Serial
        3600       ; Refresh
        1800       ; Retry
        604800     ; Expire
        86400 )    ; Minimum TTL

@       IN  NS  hq-srv.${DOMAIN_NAME}.
hq-srv  IN  A   192.168.100.2
hq-rtr  IN  A   192.168.100.1
hq-cli  IN  A   192.168.200.10
br-rtr  IN  A   192.168.10.1
br-fw   IN  A   172.16.2.2
br-srv  IN  A   192.168.10.2
EOF

    cat << EOF > "${zone_dir}/db.192.168.100"
\$TTL 86400
@   IN  SOA hq-srv.${DOMAIN_NAME}. root.${DOMAIN_NAME}. (
        2026121501 3600 1800 604800 86400 )
@   IN  NS  hq-srv.${DOMAIN_NAME}.
1   IN  PTR hq-rtr.${DOMAIN_NAME}.
2   IN  PTR hq-srv.${DOMAIN_NAME}.
EOF

    cat << EOF > "${zone_dir}/db.192.168.200"
\$TTL 86400
@   IN  SOA hq-srv.${DOMAIN_NAME}. root.${DOMAIN_NAME}. (
        2026121501 3600 1800 604800 86400 )
@   IN  NS  hq-srv.${DOMAIN_NAME}.
1   IN  PTR hq-rtr.${DOMAIN_NAME}.
10  IN  PTR hq-cli.${DOMAIN_NAME}.
EOF

    cat << EOF > "${zone_dir}/db.192.168.10"
\$TTL 86400
@   IN  SOA hq-srv.${DOMAIN_NAME}. root.${DOMAIN_NAME}. (
        2026121501 3600 1800 604800 86400 )
@   IN  NS  hq-srv.${DOMAIN_NAME}.
1   IN  PTR br-rtr.${DOMAIN_NAME}.
2   IN  PTR br-srv.${DOMAIN_NAME}.
EOF

    chown -R named:named "${bind_dir}" "${zone_dir}" 2>/dev/null || true
    systemctl enable --now bind
    systemctl restart bind

    etcnet_write_static_iface "${HQ_SRV_IF}" "${HQ_SRV_IP}" "${HQ_SRV_GW}" "127.0.0.1"
    printf "search %s\nnameserver 127.0.0.1\n" "${DOMAIN_NAME}" > /etc/resolv.conf

    configure_ssh
    echo "[OK] HQ-SRV и DNS BIND настроены."
}

configure_br_srv() {
    echo "[*] Настройка BR-SRV..."
    configure_timezone_and_user "br-srv"
    etcnet_write_static_iface "${BR_SRV_IF}" "${BR_SRV_IP}" "${BR_SRV_GW}" "192.168.100.2"
    systemctl restart network 2>/dev/null || service network restart
    printf "search %s\nnameserver 192.168.100.2\n" "${DOMAIN_NAME}" > /etc/resolv.conf
    configure_ssh
    echo "[OK] BR-SRV настроен."
}

configure_hq_cli() {
    echo "[*] Настройка HQ-CLI (создание VLAN ${VLAN_CLI_ID} и получение IP по DHCP)..."
    configure_timezone_and_user "hq-cli"

    modprobe 8021q 2>/dev/null || true
    mkdir -p /etc/modules-load.d
    echo "8021q" > /etc/modules-load.d/8021q.conf

    local phys_if
    phys_if=$(ip -o link show | awk -F': ' '$2 != "lo" && $2 !~ /\./ && $2 !~ /^vlan/ && $2 !~ /^gre/ {print $2; exit}')
    phys_if="${phys_if:-ens19}"
    echo "[*] Используемый физический интерфейс на HQ-CLI: ${phys_if}"

    if systemctl is-active --quiet NetworkManager 2>/dev/null && command -v nmcli >/dev/null 2>&1; then
        echo "[*] Обнаружен активный NetworkManager — создаём VLAN ${VLAN_CLI_ID} через nmcli..."
        nmcli connection delete "vlan${VLAN_CLI_ID}" >/dev/null 2>&1 || true
        nmcli connection delete "${phys_if}.${VLAN_CLI_ID}" >/dev/null 2>&1 || true
        nmcli device set "${phys_if}" managed yes >/dev/null 2>&1 || true
        nmcli connection add type vlan con-name "vlan${VLAN_CLI_ID}" dev "${phys_if}" id "${VLAN_CLI_ID}" ipv4.method auto ipv6.method ignore
        nmcli connection up "vlan${VLAN_CLI_ID}"
    else
        echo "[*] Используется etcnet — создаём /etc/net/ifaces/${phys_if}.${VLAN_CLI_ID}..."
        etcnet_write_raw_trunk "${phys_if}"
        mkdir -p "/etc/net/ifaces/${phys_if}.${VLAN_CLI_ID}"
        cat << EOF > "/etc/net/ifaces/${phys_if}.${VLAN_CLI_ID}/options"
TYPE=vlan
HOST=${phys_if}
VID=${VLAN_CLI_ID}
BOOTPROTO=dhcp
ONBOOT=yes
DISABLED=no
EOF
        systemctl restart network 2>/dev/null || service network restart
        sleep 2
        if ! ip -4 addr show "${phys_if}.${VLAN_CLI_ID}" 2>/dev/null | grep -q "inet "; then
            command -v dhcpcd >/dev/null 2>&1 && dhcpcd "${phys_if}.${VLAN_CLI_ID}" 2>/dev/null || true
            command -v dhclient >/dev/null 2>&1 && dhclient "${phys_if}.${VLAN_CLI_ID}" 2>/dev/null || true
        fi
    fi

    sleep 2
    if ip -4 addr show | grep -q "192.168.200."; then
        echo "[OK] VLAN ${VLAN_CLI_ID} поднят, адрес по DHCP получен:"
        ip -br a | grep "200"
    else
        echo "[WARN] Интерфейс VLAN ${VLAN_CLI_ID} создан, но DHCP-адрес из 192.168.200.0/28 ещё не получен."
        echo "       Проверьте: 1) запущен ли dhcpd на HQ-RTR; 2) включён ли VLAN aware на мосту гипервизора."
    fi

    configure_ssh
}

ROLE=$(choose_role_mod1)

echo ""
echo "Выберите задание / сервис для настройки на ${ROLE}:"
echo "  0 - Все задания для ${ROLE} (полная настройка)"
echo "  1 - Сеть: hostname, интерфейсы, VLAN, GRE, маршрутизация"
echo "  2 - Межсетевой экран / NAT (iptables MASQUERADE)"
echo "  3 - Пользователь (sudo) и SSH (порт, AllowUsers, баннер)"
echo "  4 - Динамическая маршрутизация OSPF (FRR)"
echo "  5 - DHCP-сервер (HQ-RTR)"
echo "  6 - DNS-сервер BIND (HQ-SRV)"
echo "  7 - Часовой пояс (Timezone)"
read -r -p "Номер пункта / Option [0]: " TASK_OPT
TASK_OPT="${TASK_OPT:-0}"

if [[ "${ROLE}" == "HQ-RTR" ]]; then
    read -r -p "HQ-RTR ${HQ_RTR_WAN_IF} (->ISP) [${HQ_RTR_WAN_IP}]: " in_val
    HQ_RTR_WAN_IP="${in_val:-$HQ_RTR_WAN_IP}"
    read -r -p "Интерфейс HQ-RTR для SRV/MGMT / Trunk IF [${HQ_RTR_TRUNK_IF}]: " in_val
    HQ_RTR_TRUNK_IF="${in_val:-$HQ_RTR_TRUNK_IF}"
    read -r -p "VLAN ID для HQ-SRV [${VLAN_SRV_ID}]: " in_val
    VLAN_SRV_ID="${in_val:-$VLAN_SRV_ID}"
    read -r -p "VLAN ID для HQ-CLI [${VLAN_CLI_ID}]: " in_val
    VLAN_CLI_ID="${in_val:-$VLAN_CLI_ID}"
    read -r -p "SRV и клиент на один интерфейс? / Same IF for SRV & CLI? (д/н) [д]: " same_if
    same_if="${same_if:-д}"
    if [[ "${same_if,,}" == "д" || "${same_if,,}" == "y" ]]; then
        HQ_RTR_CLI_IF="${HQ_RTR_TRUNK_IF}"
    else
        read -r -p "Интерфейс HQ-RTR для HQ-CLI [ens21]: " in_val
        HQ_RTR_CLI_IF="${in_val:-ens21}"
    fi
    read -r -p "VLAN ID для MGMT [${VLAN_MGMT_ID}]: " in_val
    VLAN_MGMT_ID="${in_val:-$VLAN_MGMT_ID}"
    read -r -p "HQ-RTR vlan${VLAN_SRV_ID} [${HQ_VLAN100_IP}]: " in_val
    HQ_VLAN100_IP="${in_val:-$HQ_VLAN100_IP}"
    read -r -p "HQ-RTR vlan${VLAN_CLI_ID} [${HQ_VLAN200_IP}]: " in_val
    HQ_VLAN200_IP="${in_val:-$HQ_VLAN200_IP}"
    read -r -p "HQ-RTR vlan${VLAN_MGMT_ID} [${HQ_VLAN999_IP}]: " in_val
    HQ_VLAN999_IP="${in_val:-$HQ_VLAN999_IP}"
    read -r -p "HQ-RTR gre1 адрес / IP [${HQ_GRE_IP}]: " in_val
    HQ_GRE_IP="${in_val:-$HQ_GRE_IP}"
    read -r -p "BR-RTR gre1 адрес (peer) [${BR_GRE_IP}]: " in_val
    BR_GRE_IP="${in_val:-$BR_GRE_IP}"
    read -r -p "Порт SSH / SSH Port [${SSH_PORT}]: " in_val
    SSH_PORT="${in_val:-$SSH_PORT}"
    read -r -p "Часовой пояс / Timezone [${TZ_NAME}]: " in_val
    TZ_NAME="${in_val:-$TZ_NAME}"
fi

case "${ROLE}" in
    ISP)
        case "${TASK_OPT}" in
            0) configure_isp ;;
            1|2) configure_isp ;;
            3) configure_ssh ;;
            7) configure_timezone_and_user "isp" ;;
            *) configure_isp ;;
        esac
        ;;
    HQ-RTR)
        case "${TASK_OPT}" in
            0)
                configure_hq_rtr_network
                configure_hq_rtr_firewall
                configure_ssh
                configure_hq_rtr_ospf
                configure_hq_rtr_dhcp
                ;;
            1) configure_hq_rtr_network ;;
            2) configure_hq_rtr_firewall ;;
            3) configure_ssh ;;
            4) configure_hq_rtr_ospf ;;
            5) configure_hq_rtr_dhcp ;;
            7) configure_timezone_and_user "hq-rtr" ;;
            *) echo "[WARN] Пункт ${TASK_OPT} не относится к HQ-RTR." ;;
        esac
        ;;
    BR-RTR|BR-FW)
        case "${TASK_OPT}" in
            0|1|2|4) configure_br_rtr_or_fw "${ROLE}" ;;
            3) configure_ssh ;;
            7) configure_timezone_and_user "${ROLE,,}" ;;
            *) configure_br_rtr_or_fw "${ROLE}" ;;
        esac
        ;;
    HQ-SRV)
        case "${TASK_OPT}" in
            0|1|6) configure_hq_srv_dns ;;
            3) configure_ssh ;;
            7) configure_timezone_and_user "hq-srv" ;;
            *) configure_hq_srv_dns ;;
        esac
        ;;
    BR-SRV)
        case "${TASK_OPT}" in
            0|1) configure_br_srv ;;
            3) configure_ssh ;;
            7) configure_timezone_and_user "br-srv" ;;
            *) configure_br_srv ;;
        esac
        ;;
    HQ-CLI)
        case "${TASK_OPT}" in
            0|1) configure_hq_cli ;;
            3) configure_ssh ;;
            7) configure_timezone_and_user "hq-cli" ;;
            *) configure_hq_cli ;;
        esac
        ;;
esac

echo ""
echo "=== ИТОГ НАСТРОЙКИ МОДУЛЯ 1 (${ROLE}) ==="
ip -br a
ss -tulpn | grep -q ":${SSH_PORT} " && echo "SSH слушает порт ${SSH_PORT}" || echo "SSH не слушает ${SSH_PORT}"
if [[ "${ROLE}" == "HQ-RTR" ]]; then
    echo "DHCPD: $(systemctl is-active dhcpd 2>/dev/null || echo inactive)"
    echo "Ожидание OSPF (10 сек)..."
    sleep 10
    command -v vtysh >/dev/null 2>&1 && vtysh -c "show ip ospf neighbor"
elif [[ "${ROLE}" == "BR-RTR" ]]; then
    echo "Ожидание OSPF (10 сек)..."
    sleep 10
    command -v vtysh >/dev/null 2>&1 && vtysh -c "show ip ospf neighbor"
fi

echo ""
echo "=== Гайд проверки для ${ROLE} (после перезагрузки) ==="
echo "1) Проверить интерфейсы и маршруты: ip -br a && ip route"
echo "2) Проверить чистоту файлов и историю: ls -la /root /tmp && history | tail -n 15"
echo "3) Очистить временные отчёты: rm -f /root/report_*.txt /tmp/sshd_err"

read -r -p "Перезагрузить ${ROLE} сейчас? / Reboot ${ROLE} now? (y/n) [y]: " reb_ans
reb_ans="${reb_ans:-y}"
if [[ "${reb_ans,,}" == "y" || "${reb_ans,,}" == "д" ]]; then
    rm -f /root/report_*.txt /tmp/sshd_err 2>/dev/null || true
    reboot
fi
