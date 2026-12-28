# 온프레미스 ↔ AWS 검증 기록 (2026-12-28)

기준: 제공된 실제 터미널 로그 및 이한님 Discord 결과 공유. 아래 측정은 소규모 실습 샘플이며 장기 성능 또는 가용성 SLA를 보장하지 않는다.

| 시험 | 결과 | 증빙 |
|---|---|---|
| 온프레미스 내부 HTTP | 200 OK | hack-router curl -I 172.16.10.20 |
| Tailscale Router 1 | DERP 68ms → direct 8ms | tailscale ping |
| Tailscale Router 2 | DERP 63ms → direct 6ms | tailscale ping (중지 전) |
| 10.0.0.0/16 Route | tailscale0 | ip route show table 52 |
| 온프레미스 → EC2 10.0.3.25 | 3/3, avg 7.659ms, loss 0% | 장애 해결 후 ping |
| 온프레미스 → EC2 10.0.4.244 | 3/3, avg 8.172ms, loss 0% | 장애 해결 후 ping |
| AWS RDS DNS | 10.0.6.30 (당시) | getent ahostsv4 |
| AWS RDS TCP/PostgreSQL 응답 | accepting connections | pg_isready (장애 해결 후) |
| AWS Backup EC2 → 온프레미스 DB | SELECT 성공, source_ip=10.0.4.85 | 이한님 보고 |
| 원본 IP 및 데이터 확인 | row_count=3, total_quantity=60 | 이한님 보고, SNAT 없음 확인 |
| 복제 계정 권한 | LOGIN=t, REPLICATION=t, SELECT=t | pg_roles, has_table_privilege |
| 로컬 pg_dump | exit 0, 4.5KB CUSTOM gzip | pg_dump --role=catteam_backup, pg_restore -l |
| S3 백업 | 12:25 업로드 성공 | 이한님 보고 (S3 직접 확인하지 않음) |

## 재검증 명령어

```bash
# hack-server
ip route get 10.0.3.25
ping -c 3 10.0.3.25
ping -c 3 10.0.4.244
# 실제 RDS Endpoint는 환경 변수에만 지정한다.
pg_isready -h "$RDS_ENDPOINT" -p 5432 -t 5
```

```sql
SELECT inet_client_addr() AS source_ip,
       COUNT(*) AS row_count,
       SUM(quantity) AS total_quantity
FROM public.migration_test;
```

## 아직 별도 검증 필요

- Router 2의 10.0.0.0/16 승인 상태 확인 및 실제 Cold Standby 장애 전환 시험
- RDS 로그인 권한, 논리적 복제 초기 복사·변경 반영 및 정합성 검증
- S3 파일의 해시 비교 및 RDS 복원 검증
- 역방향 복제/롤백, RPO/RTO 실측

`pg_isready`는 PostgreSQL 응답 가능 여부를 확인한 것으로 RDS 계정 로그인 또는 이관 완료를 의미하지 않는다. S3 저장 성공과 실제 복구 성공도 별개의 시험이다.
