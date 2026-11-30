\pset pager off
SELECT current_user, current_database();

BEGIN;

\echo '1. Внешняя таблица и проверка чтения'
CREATE EXTERNAL TABLE team12.team12_ext (
    pickup_day date,
    pickup_zone_id integer,
    passenger_count numeric,
    trip_distance numeric,
    amount_cents bigint,
    vendor_id integer,
    pickup_at timestamp,
    dropoff_at timestamp
)
LOCATION (:'csv_uri')
FORMAT 'CSV' (HEADER DELIMITER ',')
ENCODING 'UTF8';

SELECT count(*) AS external_rows FROM team12.team12_ext
\gset
\echo 'Строк во внешней таблице:' :external_rows

\echo '2. Внутренняя таблица'
CREATE TABLE team12.team12_taxi AS
SELECT * FROM team12.team12_ext
DISTRIBUTED BY (pickup_at);

\echo '3. Распределение по сегментам'
SELECT gp_segment_id, count(*) AS trips
FROM team12.team12_taxi
GROUP BY gp_segment_id
ORDER BY gp_segment_id;

WITH segments AS (
    SELECT gp_segment_id::integer AS segment_id, count(*) AS trips
    FROM team12.team12_taxi
    GROUP BY gp_segment_id
)
SELECT coalesce(sum(trips), 0) AS taxi_rows,
       coalesce(round(max(trips)::numeric / nullif(min(trips), 0), 3)::text,
                'n/a') AS skew,
       coalesce(array_agg(segment_id ORDER BY segment_id) = ARRAY[0, 1]
                AND max(trips) <= 2 * min(trips), false) AS balanced
FROM segments
\gset
\echo 'Строк во внутренней таблице:' :taxi_rows
\echo 'Перекос max/min:' :skew

\echo '4. Поездки по часу посадки'
SELECT extract(hour FROM pickup_at)::int AS pickup_hour,
       count(*) AS trips,
       round(avg(trip_distance), 2) AS avg_distance_miles
FROM team12.team12_taxi
GROUP BY 1
ORDER BY 1;

\echo '5. Топ-10 зон посадки по количеству поездок'
SELECT z.location_id, z.borough, z.zone,
       count(*) AS trips,
       round(sum(t.amount_cents) / 100.0, 2) AS revenue_usd
FROM team12.team12_taxi AS t
JOIN public.taxi_zones AS z ON z.location_id = t.pickup_zone_id
GROUP BY z.location_id, z.borough, z.zone
ORDER BY trips DESC, z.location_id
LIMIT 10;

\echo '6. Дневная витрина'
CREATE TABLE team12.team12_daily AS
SELECT pickup_day,
       count(*) AS trips,
       round(sum(amount_cents) / 100.0, 2) AS revenue_usd,
       avg(trip_distance) AS avg_distance_miles
FROM team12.team12_taxi
GROUP BY pickup_day
DISTRIBUTED RANDOMLY;

SELECT pickup_day, trips, revenue_usd,
       round(avg_distance_miles, 2) AS avg_distance_miles
FROM team12.team12_daily
ORDER BY pickup_day;

SELECT coalesce(sum(trips), 0) AS daily_trips FROM team12.team12_daily
\gset
\echo 'Сумма поездок в витрине:' :daily_trips

SELECT :source_rows = :external_rows
   AND :source_rows = :taxi_rows
   AND :source_rows = :daily_trips
   AND :'balanced'::boolean AS checks_ok
\gset

\if :checks_ok
    \echo 'Проверка строк и сегментов пройдена'
\else
    DO $$ BEGIN
        RAISE EXCEPTION 'Не совпали счётчики или превышен перекос 2x';
    END; $$;
\endif

\echo '7. Статистика и уборка'
ANALYZE team12.team12_taxi;
ANALYZE team12.team12_daily;
DROP EXTERNAL TABLE team12.team12_ext;

COMMIT;

SELECT to_regclass('team12.team12_ext') IS NULL AS external_table_removed;

SELECT pg_total_relation_size('team12.team12_taxi') AS taxi_bytes,
       pg_total_relation_size('team12.team12_daily') AS daily_bytes;
