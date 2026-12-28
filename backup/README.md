
# Backup & Disaster Recovery - 이상훈

온프레미스 PostgreSQL 데이터의 AWS S3 백업 및 RDS 복구를 담당한다.

## 1. 목적

온프레미스 환경에서 운영 중인 PostgreSQL 데이터를 AWS S3에 독립적으로 백업하고, 온프레미스 장애 발생 시 백업 데이터를 AWS RDS로 복원할 수 있도록 구성한다.

## 2. 대상 환경

| 항목 | 설정 |
|---|---|
| Source DB | PostgreSQL 16.16 |
| Source Host | 172.16.10.20 |
| Source Port | 5432 |
| Database | catteam |
| Backup User | catteam_backup |
| Backup Tool | pg_dump |
| Backup Storage | Amazon S3 |
| Recovery Target | Amazon RDS PostgreSQL |

## 3. 백업 아키텍처

1. AWS 백업 서버에서 온프레미스 DB에 접속한다.
2. pg_dump를 이용해 데이터베이스 백업 파일을 생성한다.
3. SHA-256 해시를 생성해 백업 파일의 무결성을 확인한다.
4. 백업 파일과 해시 파일을 Amazon S3에 업로드한다.
5. S3 업로드 결과를 확인하고 백업 이력을 기록한다.

## 4. 복구 절차

1. 장애 상황을 확인하고 복구 대상 RDS를 준비한다.
2. AWS 백업 서버에서 S3 백업 파일을 다운로드한다.
3. SHA-256 해시를 비교해 파일 무결성을 확인한다.
4. pg_restore를 이용해 RDS에 데이터를 복원한다.
5. 테이블 및 데이터 건수를 확인해 복구 결과를 검증한다.
6. 애플리케이션의 DB 연결 정보를 복구 대상 RDS로 전환한다.

## 5. 보안

- DB 비밀번호 및 AWS 자격 증명을 저장소에 기록하지 않는다.
- AWS 백업 서버에는 IAM Role 기반 권한을 적용한다.
- S3 서버 측 암호화를 적용한다.
- 백업 파일의 SHA-256 해시를 검증한다.
- 백업 파일 보관 기간과 삭제 정책을 적용한다.

## 6. 장애 대응

| 장애 | 대응 |
|---|---|
| 온프레미스 DB 장애 | S3 백업을 이용해 AWS RDS 복구 |
| 백업 실패 | 실패 여부 확인 및 이메일 알림 |
| 백업 파일 손상 | SHA-256 검증 및 정상 백업 파일 선택 |
| RDS 장애 | RDS Multi-AZ 자동 장애 조치 |
| 데이터 손상 | RDS PITR 또는 S3 독립 백업 복구 |

## 7. RPO / RTO

장애 유형별 목표 복구 시점(RPO)과 목표 복구 시간(RTO)을 별도 문서로 관리한다.

실제 복구 테스트를 통해 측정한 결과와 목표값을 구분한다.

## 8. 진행 상태

- [x] 온프레미스 PostgreSQL 백업 계정 구성 확인
- [x] 로컬 pg_dump 테스트 및 SHA-256 생성 확인
- [ ] AWS 백업 서버에서 온프레미스 DB 접속 검증
- [ ] S3 업로드 및 무결성 검증
- [ ] S3 백업 파일 다운로드 검증
- [ ] AWS RDS 복구 테스트
- [ ] 장애 대응 및 RPO/RTO 문서화
