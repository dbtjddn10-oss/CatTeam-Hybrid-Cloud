# DB 이관 · 데이터 정합성 검증 · 롤백 계획

- 상태: 설계 및 검증 기준 정리 (실제 이관/복제 테스트 미실행)
- 대상: 온프레미스 PostgreSQL -> AWS RDS PostgreSQL 16 (Tailscale 터널 경유)

## 1. 이관 순서 (사내 -> RDS)
1. 사전 준비: 사내 DB `wal_level = logical` 설정 후 재시작, RDS에 동일 스키마 생성
2. 논리 복제: 사내 DB `PUBLICATION`, RDS `SUBSCRIPTION` 생성 후 동기화
3. 서비스 전환: 사내 쓰기 중지 -> 마지막 데이터 도착 확인 -> 복제 종료 -> 시퀀스 값 수동 맞춤 -> RDS 접속 전환

## 2. 데이터 정합성 검증
- 테이블별 행 수(`SELECT count(*)`) 일치 확인
- 시퀀스(`last_value` / `max(id)`) 값 비교 (RDS 시퀀스 >= 현재 최대 ID)
- 최근 데이터 샘플 조회 및 테스트 `INSERT` 1건 확인

## 3. 롤백 순서 (RDS -> 사내)
- 전환 후 `rds.logical_replication = 1` 기반 역방향 복제 유지
- 장애 시 AWS 쓰기 중지 -> 사내 DB 동기화 확인 -> 역방향 복제 종료 -> 시퀀스 맞춤 -> 사내 DB 접속 복구
