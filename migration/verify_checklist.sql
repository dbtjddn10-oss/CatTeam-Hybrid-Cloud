-- 1. 테이블별 행 수 확인
SELECT schemaname, relname, n_live_tup
FROM pg_stat_user_tables
ORDER BY relname;

-- 2. 시퀀스 현재 값 확인
SELECT schemaname, sequencename, last_value
FROM pg_sequences
ORDER BY sequencename;

-- 3. 최근 데이터 샘플 확인 (실제 테이블/PK 컬럼명으로 교체)
-- SELECT * FROM <table_name> ORDER BY id DESC LIMIT 5;
