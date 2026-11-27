/// Hand-written config for the M0 platform check (SPEC §10 M0).
/// Replace the proxy under `proxies:` with a real node before connecting.
const sampleConfig = r'''
mixed-port: 7890
mode: rule
log-level: info
ipv6: true
unified-delay: true
find-process-mode: off

dns:
  enable: true
  ipv6: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  default-nameserver: [223.5.5.5, 119.29.29.29]
  nameserver:
    - https://223.5.5.5/dns-query
    - https://doh.pub/dns-query
  proxy-server-nameserver:
    - https://223.5.5.5/dns-query

proxies:
  # Paste your own node here, for example VLESS + Reality:
  - name: my-node
    type: vless
    server: example.com
    port: 443
    uuid: 00000000-0000-0000-0000-000000000000
    network: tcp
    tls: true
    udp: true
    flow: xtls-rprx-vision
    servername: www.microsoft.com
    client-fingerprint: chrome
    reality-opts:
      # Placeholder with a valid format so the sample parses; replace with yours.
      public-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
      short-id: ""

proxy-groups:
  - name: 节点选择
    type: select
    proxies: [my-node, DIRECT]

rules:
  - DOMAIN-SUFFIX,cn,DIRECT
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - MATCH,节点选择
''';
