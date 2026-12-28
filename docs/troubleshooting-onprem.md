# 트러블슈팅: 하이브리드 네트워크 TCP 5432 연결 실패

2026-12-28 · 온프레미스/라우팅/보안 담당 유성우

## 발견한 문제

- hack-server → AWS Private EC2 두 대: Ping 성공, 0% loss.
- hack-server → AWS RDS TCP 5432: `No route to host`, `pg_isready: no response`.
- AWS Backup EC2(10.0.4.85) → hack-server TCP 5432: 팀원 테스트에서 `No route to host` 보고.
- RDS DNS는 10.0.6.30으로 해석됐으며 hack-server의 `ip route get`은 ens192 및 172.16.10.10을 경유했다.

## 분석 및 조치

1. hack-server: PostgreSQL이 172.16.10.20:5432에서 리스닝하며 AWS 네 서브넷의 rich rule과 pg_hba.conf 설정이 이미 존재함을 확인.
2. hack-router: `public`의 `forward: no`, `tailscale0` 명시적 Zone 없음. iptables FORWARD의 `ts-forward` 점프와 nftables `inet firewalld filter_FORWARD` 마지막 `reject with icmpx admin-prohibited` 확인.
3. 라우터 방화벽 전달 정책 누락을 원인으로 판단. 기존 /etc/firewalld 백업 후 `catteam-ts` Zone과 `ct-aws-to-lan`, `ct-lan-to-aws` Policy를 생성. priority -100, target CONTINUE, 지정 TCP 5432 및 실습 ICMP 허용. 전체 방화벽 비활성화나 전 포트 허용을 하지 않았다.
4. `firewall-cmd --check-config` 및 reload 성공, 두 정책 active 확인. 재시험으로 RDS 응답 및 EC2 통신 성공, AWS Backup EC2에서도 실제 SELECT 성공 보고를 확보.

## 정책 요약

| 방향 | 출발지 | 목적지 | 허용 |
|---|---|---|---|
| AWS → LAN | 10.0.3/4/5/6.0/24 (각각) | 172.16.10.20/32 | TCP 5432 |
| LAN → AWS | 172.16.10.20/32 | 10.0.5.0/24, 10.0.6.0/24 | TCP 5432 |
| 양방향 | 172.16.10.0/24 ↔ 10.0.0.0/16 | 반대편 사설망 | ICMP |

`public`에 NAT/LAN NIC가 함께 있는 기존 구성은 유지했으며 IP/서비스로 전달 범위를 제한했다. 운영 환경에서는 전용 LAN Zone, 추가적인 접근 정책, 인증서/TLS와 로깅 등도 검토한다. SNAT은 사용하지 않아 백업 서버 원본 IP가 DB에서 확인됐다.

## 추가 운영 이슈

Apache가 재부팅 시 NIC 주소를 받기 전에 시작해 `Cannot assign requested address`로 실패한 기록이 있다. `network-online.target` 드롭인, wait-online 활성화 및 서비스 재시작을 적용했고 이후 HTTP 200 응답을 확인했다. 이후 부팅 시 자동 복구 여부는 별도 검증 대상이다.
