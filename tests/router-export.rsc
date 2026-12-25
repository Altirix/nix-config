# 2026-12-01 10:00:00 by RouterOS 7.24.2
# model = RB4011iGS+
# serial number = 0A1B2C3D4E5F
/interface bridge
add name=bridge
/interface wireguard
add listen-port=13231 mtu=1420 name=wg-vpn
/ip dns
set allow-remote-requests=yes servers=1.1.1.1,8.8.8.8
/ip dns adlist
add url="https://threatfox-api.abuse.ch/v2/files/exports/00112233445566778899aa\
    bbccddeeff0011223344556677/hostfile.txt"
/ip firewall filter
add action=accept chain=forward comment="labs: edge to mcp" connection-state=\
    new dst-address=10.100.1.11 dst-port=8102,9200-9299 protocol=tcp
