# 온프레미스 구축 및 연동 가이드

담당: 유성우 · KT Cloud 인프라 6회차 CatTeam 해커톤 (2026-12-24~29)

> 실제 사용한 설정을 재현용으로 정리한 파일이다. 스크립트 자체는 문법 확인용이며 신규 VM에서 통합 실행 검증하지 않았다. 현재 동작 중인 실습 VM에는 재실행하지 않는다. VMware 콘솔/스냅샷을 준비하고 신규 실습 VM에만 순서대로 적용한다. 인증키·DB 비밀번호·AWS 자격 증명은 저장소에 기록하지 않는다.

## 1. 네트워크

| VM | OS | NAT (DHCP, 실습 당시) | Host-only VMnet2 | 역할 |
|---|---|---|---|---|
| hack-router | Rocky Linux 8.10 | ens160 / 172.16.8.134 | ens192 / 172.16.10.10/24 | Subnet Router |
| hack-server | Rocky Linux 8.10 | ens160 / 172.16.8.135 | ens192 / 172.16.10.20/24 | Apache, PostgreSQL |

- VMnet2: 172.16.10.0/24, Host-only, VM끼리 통신. NAT 기본 게이트웨이는 ens160 (실습 당시 172.16.8.2).
- DHCP 주소는 환경별로 달라질 수 있다. Host-only NIC에는 기본 게이트웨이를 지정하지 않는다.
- AWS VPC: 10.0.0.0/16. AWS 서브넷과 온프레미스 CIDR은 겹치지 않는다.
- `hack-server`에는 Tailscale을 직접 설치하지 않는다. 10.0.0.0/16 및 100.64.0.0/10 경로는 172.16.10.10을 경유한다.
- NIC 이름 및 NetworkManager 연결 프로필이 일치하는지 반드시 먼저 확인한다. IP 충돌 여부도 확인한다.

```bash
ip -br addr
nmcli connection show
ip route
# VMware 콘솔에서 VM별 실행 (기존 연결 재활성화로 SSH가 끊길 수 있음)
sudo bash network-setup.sh router   # hack-router에서만
sudo bash network-setup.sh server   # hack-server에서만
```

## 2. Tailscale Subnet Router (hack-router)

```bash
sudo bash tailscale-setup.sh
```

인터랙티브 로그인 후 Tailnet 관리 콘솔에서 `172.16.10.0/24` 광고 경로를 승인한다. AWS Router는 10.0.0.0/16을 광고하고 반대쪽 경로를 수락한다. 양쪽 SNAT을 비활성화해 원본 IP를 유지한다. IPv4 중심 실습이며 IPv6 포워딩은 별도 범위다.

AWS Router의 Source/Destination Check 비활성화 및 관련 서브넷 Route Table의 172.16.10.0/24 반환 경로가 필요하다. 주 라우터에 대한 10.0.0.0/16 승인 후 통신을 검증한다. 예비 라우터는 팀의 Cold Standby 절차에 맞추고 승인 여부 및 실제 전환을 별도 검증한다. Tailnet 접근 정책 또한 양방향 네트워크를 허용해야 한다.

```bash
tailscale status
ip route show table 52
sysctl net.ipv4.ip_forward
```

## 3. Firewalld

`hack-router`: 기존 public Zone(ens160, ens192)을 유지하고 tailscale0의 전용 Zone을 만든다. 두 방향의 정책을 생성해 지정된 출발지·목적지 및 TCP 5432/ICMP만 명시적으로 허용한다. `hack-server`: public Zone에 HTTP(온프레미스) 및 AWS 지정 대역의 5432 접근만 추가한다. 적용 시 다른 기존 규칙과 충돌 여부를 확인한다.

```bash
sudo bash firewall-setup.sh router  # hack-router에서만
sudo bash firewall-setup.sh server  # hack-server에서만
```

firewalld가 활성 상태여야 한다. 기존 SSH 서비스는 변경하지 않는다. DB 서버의 접근 규칙은 인증 설정과 함께 적용한다.

## 4. Apache 및 PostgreSQL 16 (hack-server)

웹 서버: `sudo dnf install -y httpd`, `/etc/httpd/conf/httpd.conf`의 Listen을 `172.16.10.20:80`으로 변경하고 `/var/www/html/index.html`에 실습용 페이지를 배치한다. IP 설정 지연에 따른 부팅 오류를 방지하기 위해 다음 systemd 드롭인과 NetworkManager wait-online을 이용했다.

```ini
# /etc/systemd/system/httpd.service.d/10-network-online.conf
[Unit]
Wants=network-online.target
After=network-online.target
```

```bash
sudo systemctl enable NetworkManager-wait-online.service
sudo systemctl daemon-reload
sudo apachectl configtest
sudo systemctl enable --now httpd
curl -I --max-time 5 http://172.16.10.20
```

새 PostgreSQL 클러스터에서만 초기화를 진행한다.

```bash
sudo dnf module install -y postgresql:16/server
sudo postgresql-setup --initdb
sudo systemctl enable --now postgresql
sudo -u postgres psql -c "ALTER SYSTEM SET listen_addresses = 'localhost,172.16.10.20';"
sudo -u postgres psql -c "ALTER SYSTEM SET wal_level = 'logical';"
sudo -u postgres psql -c "ALTER SYSTEM SET password_encryption = 'scram-sha-256';"
sudo systemctl restart postgresql
sudo -u postgres psql -c 'SHOW wal_level;'
# 암호 입력용 터미널 사용. 비밀번호를 명령행이나 SQL 파일에 넣지 않는다.
sudo install -m 0644 postgresql-setup.sql /tmp/catteam-postgresql-setup.sql
sudo -u postgres psql -f /tmp/catteam-postgresql-setup.sql
```

`pg_hba.catteam.conf.example`의 네 줄을 기존 `/var/lib/pgsql/data/pg_hba.conf`에 중복 없이 추가하되, 앞선 규칙이 해당 연결을 차단하지 않는지 확인한다. 비밀번호는 강력한 새 값을 계정별로 지정하고 담당자에게만 안전하게 전달한다.

```bash
sudo cp -a /var/lib/pgsql/data/pg_hba.conf /var/lib/pgsql/data/pg_hba.conf.catteam.bak
# 신규 클러스터에서 한 번만 추가
sudo tee -a /var/lib/pgsql/data/pg_hba.conf < pg_hba.catteam.conf.example >/dev/null
sudo -u postgres psql -c 'SELECT line_number,error FROM pg_hba_file_rules WHERE error IS NOT NULL;'
# 오류가 없는지 확인 후 적용
sudo systemctl reload postgresql
sudo ss -lntp | grep ':5432'
```

## 5. 접속/권한 검증

```sql
SELECT rolname, rolcanlogin, rolreplication,
       has_table_privilege(rolname,'public.migration_test','SELECT') AS can_read
FROM pg_roles WHERE rolname='catteam_repl';
```

`catteam_repl`은 LOGIN/REPLICATION/SELECT가 참인 별도 복제 계정이다. `catteam_backup`은 읽기 및 백업용 계정이다. 애플리케이션 계정 `catteam_app`은 원격 AWS HBA 허용 대상이 아니다. 비밀번호 또는 접속 문자열의 비밀 값은 이 저장소에 넣지 않는다. 원격 Tailscale 암호화와 별개로 PostgreSQL 자체 TLS 사용 여부는 별도 검증해야 한다.

논리적 복제는 RDS에서 테이블 구조를 먼저 준비하고 초기 복사를 수행해야 한다. 스키마 DDL·시퀀스 상태는 자동 복제되지 않으므로 팀에서 Cutover 전에 동기화한다. 기존 데이터가 있는데 초기 복사를 중복 실행하지 않도록 주의한다.

## 참고

- [Tailscale site-to-site networking](https://tailscale.com/docs/features/site-to-site)
- [RHEL 8 firewalld](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/8/html/securing_networks/using-and-configuring-firewalld_securing-networks)
- [PostgreSQL 16 logical replication restrictions](https://www.postgresql.org/docs/16/logical-replication-restrictions.html)
