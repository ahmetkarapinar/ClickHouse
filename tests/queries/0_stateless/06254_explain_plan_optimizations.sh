#!/usr/bin/env bash

# The `optimizations` option of `EXPLAIN PLAN` applies only the first N query plan optimizations and shows the plan as they
# left it. The fixed checks below do not depend on how many optimizations a query needs; the second part runs every N up to
# a bound and checks properties of the sequence of plans, so that a new optimization in the optimizer does not change the
# reference.

CURDIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../shell_config.sh
. "$CURDIR"/../shell_config.sh

SETTINGS="SET enable_analyzer = 1; SET explain_query_plan_default = 'legacy'; SET query_plan_max_optimizations_to_apply = 10000;"

${CLICKHOUSE_CLIENT} <<EOF
${SETTINGS}

SELECT '-- 1 merges one pair of expressions';
EXPLAIN optimizations = 1 SELECT k, c FROM (SELECT number % 10 AS k, count() AS c FROM numbers(1000) GROUP BY k) WHERE k = 3;

SELECT '-- the removal of redundant sortings counts as one optimization';
-- It runs first: 1 removes the sorting and merges no expression; without the removal, 1 merges a pair of expressions.
SELECT
    (SELECT countIf(explain LIKE '%Sorting%') FROM (EXPLAIN optimizations = 0 SELECT sum(number) FROM (SELECT number FROM numbers(10) ORDER BY number))),
    (SELECT countIf(explain LIKE '%Sorting%') FROM (EXPLAIN optimizations = 1 SELECT sum(number) FROM (SELECT number FROM numbers(10) ORDER BY number))),
    (SELECT countIf(explain LIKE '%Expression%') FROM (EXPLAIN optimizations = 1 SELECT sum(number) FROM (SELECT number FROM numbers(10) ORDER BY number)))
        = (SELECT countIf(explain LIKE '%Expression%') FROM (EXPLAIN optimizations = 0 SELECT sum(number) FROM (SELECT number FROM numbers(10) ORDER BY number)));
SELECT
    (SELECT countIf(explain LIKE '%Expression%') FROM (EXPLAIN optimizations = 1 SELECT sum(number) FROM (SELECT number FROM numbers(10) ORDER BY number)
        SETTINGS query_plan_remove_redundant_sorting = 0))
    < (SELECT countIf(explain LIKE '%Expression%') FROM (EXPLAIN optimizations = 0 SELECT sum(number) FROM (SELECT number FROM numbers(10) ORDER BY number)
        SETTINGS query_plan_remove_redundant_sorting = 0));

SELECT '-- nothing runs after the N-th optimization: the first pass lowers arrayJoin only after the sorting removal';
SELECT
    (SELECT countIf(explain LIKE '%Sorting%') FROM (EXPLAIN optimizations = 1
        SELECT sum(x) FROM (SELECT arrayJoin([number, number + 1]) AS x FROM (SELECT number FROM numbers(3) ORDER BY number)))),
    (SELECT countIf(explain LIKE '%ArrayJoin%') FROM (EXPLAIN optimizations = 1
        SELECT sum(x) FROM (SELECT arrayJoin([number, number + 1]) AS x FROM (SELECT number FROM numbers(3) ORDER BY number)))),
    (SELECT countIf(explain LIKE '%ArrayJoin%') FROM (EXPLAIN optimizations = 2
        SELECT sum(x) FROM (SELECT arrayJoin([number, number + 1]) AS x FROM (SELECT number FROM numbers(3) ORDER BY number))));

SELECT '-- the setting alone keeps the later passes, which make the join physical';
SELECT countIf(explain LIKE '%JoinLogical%')
FROM (EXPLAIN SELECT a.number, b.number FROM numbers(10) AS a INNER JOIN numbers(10) AS b ON a.number = b.number WHERE b.number > 5
    SETTINGS query_plan_max_optimizations_to_apply = 1);

SELECT '-- the setting does not count the removal of redundant sortings';
SELECT sum(number) FROM (SELECT number FROM numbers(10) ORDER BY number) SETTINGS query_plan_max_optimizations_to_apply = 6;

SELECT '-- the option overrides the setting';
SELECT
    (SELECT groupArray(explain) FROM (EXPLAIN optimizations = 1000 SELECT k, c FROM (SELECT number % 10 AS k, count() AS c FROM numbers(1000) GROUP BY k) WHERE k = 3
        SETTINGS query_plan_max_optimizations_to_apply = 1))
    = (SELECT groupArray(explain) FROM (EXPLAIN SELECT k, c FROM (SELECT number % 10 AS k, count() AS c FROM numbers(1000) GROUP BY k) WHERE k = 3));

SELECT '-- other options are allowed';
SELECT count() > 0 FROM (EXPLAIN json = 1, optimizations = 1 SELECT k, c FROM (SELECT number % 10 AS k, count() AS c FROM numbers(1000) GROUP BY k) WHERE k = 3);

EXPLAIN optimize = 0, optimizations = 1 SELECT 1; -- { serverError BAD_ARGUMENTS }
EXPLAIN fragments = 1, optimizations = 1 SELECT 1; -- { serverError NOT_IMPLEMENTED }
EXPLAIN tree = 1, optimizations = 1 SELECT 1; -- { serverError NOT_IMPLEMENTED }
EXPLAIN distributed = 1, optimizations = 1 SELECT 1; -- { serverError NOT_IMPLEMENTED }
EXPLAIN optimizations = -1 SELECT 1; -- { serverError INVALID_SETTING_VALUE }
EXPLAIN optimizations = 9223372036854775808 SELECT 1; -- { serverError INVALID_SETTING_VALUE }
EXPLAIN ESTIMATE optimizations = 1 SELECT 1; -- { serverError NOT_IMPLEMENTED }

DROP TABLE IF EXISTS t_explain_plan_optimizations_merge;
DROP TABLE IF EXISTS t_explain_plan_optimizations;
DROP TABLE IF EXISTS t_explain_plan_optimizations_join;
DROP TABLE IF EXISTS t_explain_plan_optimizations_plans;
CREATE TABLE t_explain_plan_optimizations (k UInt64, v UInt64) ENGINE = MergeTree ORDER BY k;
INSERT INTO t_explain_plan_optimizations SELECT number, number FROM numbers(100);
CREATE TABLE t_explain_plan_optimizations_join (k UInt64, w UInt64) ENGINE = MergeTree ORDER BY k;
INSERT INTO t_explain_plan_optimizations_join SELECT number, number FROM numbers(10);
CREATE TABLE t_explain_plan_optimizations_merge (k UInt64, v UInt64) ENGINE = Merge(currentDatabase(), '^t_explain_plan_optimizations\$');
CREATE TABLE t_explain_plan_optimizations_plans (name String, n Int64, plan Array(String)) ENGINE = MergeTree ORDER BY (name, n);

SELECT '-- the option overrides the setting also for the sets built for the index analysis and the scalar subqueries';
SELECT count() > 0 FROM (EXPLAIN optimizations = 1000 SELECT k FROM t_explain_plan_optimizations
    WHERE k IN (SELECT a.number FROM numbers(3) AS a INNER JOIN numbers(3) AS b ON a.number = b.number WHERE b.number > 0)
    SETTINGS query_plan_max_optimizations_to_apply = 1, use_index_for_in_with_subqueries = 1);
SELECT count() > 0 FROM (EXPLAIN optimizations = 1000 SELECT k FROM t_explain_plan_optimizations
    WHERE k = (SELECT max(a.number) FROM numbers(3) AS a INNER JOIN numbers(3) AS b ON a.number = b.number WHERE b.number > 0)
    SETTINGS query_plan_max_optimizations_to_apply = 1);
SELECT count() > 0 FROM (EXPLAIN optimizations = 0 SELECT k FROM t_explain_plan_optimizations
    WHERE k = (SELECT max(a.number) FROM numbers(3) AS a INNER JOIN numbers(3) AS b ON a.number = b.number WHERE b.number > 0)
    SETTINGS query_plan_max_optimizations_to_apply = 1);
SELECT '-- and also over the setting written in a subquery';
SELECT count() > 0 FROM (EXPLAIN optimizations = 1000 SELECT k FROM t_explain_plan_optimizations
    WHERE k = (SELECT max(a.number) FROM numbers(3) AS a INNER JOIN numbers(3) AS b ON a.number = b.number WHERE b.number > 0
        SETTINGS query_plan_max_optimizations_to_apply = 1));
SELECT count() > 0 FROM (EXPLAIN optimizations = 1000 SELECT k FROM t_explain_plan_optimizations
    WHERE k IN (SELECT a.number FROM numbers(3) AS a INNER JOIN numbers(3) AS b ON a.number = b.number WHERE b.number > 0
        SETTINGS query_plan_max_optimizations_to_apply = 1)
    SETTINGS use_index_for_in_with_subqueries = 1);
EOF

# The plans of every N up to this bound; a query must need fewer optimizations.
MAX_N=40
# -1 is the fully optimized plan, -2 the plan of `optimize = 0`. The names of the sets are random.
PLAN="groupArray(replaceRegexpAll(explain, '__set_[0-9_]+', '__set'))"

function record_plans
{
    local name=$1 query=$2
    echo "INSERT INTO t_explain_plan_optimizations_plans SELECT '$name', -1, $PLAN FROM (EXPLAIN actions = 1 $query);"
    echo "INSERT INTO t_explain_plan_optimizations_plans SELECT '$name', -2, $PLAN FROM (EXPLAIN actions = 1, optimize = 0 $query);"
    for n in $(seq 0 $MAX_N); do
        echo "INSERT INTO t_explain_plan_optimizations_plans SELECT '$name', $n, $PLAN FROM (EXPLAIN actions = 1, optimizations = $n $query);"
    done
}

# An exception at any N fails the test. Some sub-plans run during the optimization: a set built for the analysis of the
# primary key runs its subquery, and the optimization of one materialized CTE may run another.
{
    echo "${SETTINGS}"
    record_plans join "SELECT a.number, b.number FROM numbers(10) AS a INNER JOIN numbers(10) AS b ON a.number = b.number WHERE b.number > 5
        SETTINGS enable_join_runtime_filters = 1"
    record_plans join_mergetree "SELECT t.k, j.w FROM t_explain_plan_optimizations AS t INNER JOIN t_explain_plan_optimizations_join AS j ON t.k = j.k
        WHERE t.v > 3 ORDER BY t.k LIMIT 5"
    record_plans in "SELECT number FROM numbers(10) WHERE number IN (SELECT number FROM numbers(3))"
    record_plans in_primary_key "SELECT v FROM t_explain_plan_optimizations
        WHERE k IN (SELECT a.number FROM numbers(5) AS a JOIN numbers(5) AS b ON a.number = b.number WHERE b.number > 1)"
    record_plans cte_primary_key "WITH c AS MATERIALIZED (SELECT a.number AS k FROM numbers(10) AS a JOIN numbers(10) AS b ON a.number = b.number WHERE b.number > 5),
        r AS MATERIALIZED (SELECT k FROM t_explain_plan_optimizations WHERE k IN (SELECT k FROM c))
        SELECT * FROM r AS x, r AS y SETTINGS enable_materialized_cte = 1, use_index_for_in_with_subqueries = 1"
    record_plans cte_prewhere "WITH c AS MATERIALIZED (SELECT a.number AS k FROM numbers(10) AS a JOIN numbers(10) AS b ON a.number = b.number WHERE b.number > 5),
        r AS MATERIALIZED (SELECT k FROM t_explain_plan_optimizations WHERE v IN (SELECT k FROM c))
        SELECT * FROM r AS x, r AS y SETTINGS enable_materialized_cte = 1, use_index_for_in_with_subqueries = 0, optimize_move_to_prewhere = 1"
    record_plans merge "SELECT v FROM t_explain_plan_optimizations_merge WHERE k > 5 ORDER BY k LIMIT 3"
    record_plans aggregation_in_order "SELECT k, count() FROM t_explain_plan_optimizations GROUP BY k ORDER BY k LIMIT 10
        SETTINGS optimize_aggregation_in_order = 1"
    record_plans window "SELECT k, sum(v) OVER (PARTITION BY v % 3 ORDER BY k) FROM t_explain_plan_optimizations ORDER BY k LIMIT 5"
    record_plans distinct "SELECT DISTINCT v % 7 FROM (SELECT v FROM t_explain_plan_optimizations ORDER BY v) LIMIT 3"
    record_plans top_k "SELECT k, v FROM (SELECT k, v FROM t_explain_plan_optimizations ORDER BY v LIMIT 3) WHERE k % 2 = 0"
    record_plans union "SELECT * FROM (SELECT k FROM t_explain_plan_optimizations WHERE v = 1 UNION ALL SELECT k FROM t_explain_plan_optimizations WHERE v = 2)
        ORDER BY k LIMIT 4"
    record_plans projection "SELECT v FROM t_explain_plan_optimizations WHERE k = 1"
} | ${CLICKHOUSE_CLIENT}

${CLICKHOUSE_CLIENT} <<EOF
SELECT '-- every query: 0 is optimize = 0, the full plan is reached and kept for every larger N';
WITH
    steps AS
    (
        SELECT p.name AS name, p.n AS n, p.plan = f.plan AS is_full, p.plan = z.plan AS is_unoptimized
        FROM t_explain_plan_optimizations_plans AS p
        INNER JOIN (SELECT name, plan FROM t_explain_plan_optimizations_plans WHERE n = -1) AS f ON p.name = f.name
        INNER JOIN (SELECT name, plan FROM t_explain_plan_optimizations_plans WHERE n = -2) AS z ON p.name = z.name
        WHERE p.n >= 0
    ),
    first_full AS (SELECT name, minIf(n, is_full) AS k FROM steps GROUP BY name)
SELECT s.name, countIf(s.n = 0 AND s.is_unoptimized) = 1, countIf(s.is_full) > 0, countIf(s.n >= ff.k AND NOT s.is_full) = 0
FROM steps AS s INNER JOIN first_full AS ff ON s.name = ff.name
GROUP BY s.name
ORDER BY s.name;

SELECT '-- the join is still logical at some N, and physical before the full plan: N reaches into the second pass';
SELECT
    countIf(arrayExists(x -> x LIKE '%JoinLogical%', p.plan)) > 0,
    countIf(NOT arrayExists(x -> x LIKE '%JoinLogical%', p.plan) AND p.plan != f.plan) > 0
FROM t_explain_plan_optimizations_plans AS p
INNER JOIN (SELECT name, plan FROM t_explain_plan_optimizations_plans WHERE n = -1) AS f ON p.name = f.name
WHERE p.name = 'join' AND p.n >= 1;

SELECT '-- building the sets of IN and resolving the materialized CTEs are each one last optimization';
WITH
    full_plans AS (SELECT name, plan FROM t_explain_plan_optimizations_plans WHERE n = -1),
    first_full AS
    (
        SELECT p.name AS name, minIf(p.n, p.plan = f.plan) AS k
        FROM t_explain_plan_optimizations_plans AS p INNER JOIN full_plans AS f ON p.name = f.name
        WHERE p.n >= 0
        GROUP BY p.name
    )
SELECT p.name, arrayExists(x -> x LIKE '%DelayedCreatingSets%' OR x LIKE '%DelayedMaterializingCTEs%', p.plan)
FROM t_explain_plan_optimizations_plans AS p INNER JOIN first_full AS ff ON p.name = ff.name
WHERE p.name IN ('in', 'cte_primary_key', 'cte_prewhere') AND p.n = ff.k - 1
ORDER BY p.name;
EOF

# With a forced projection, the check runs once the optimizations before it are applied, and throws for this query, as it
# has no projection. The last N that prints must show those optimizations: the full plan, as none comes after the check
# for this query. A check that ran too early would throw for the N of the last merge of expressions, before the full plan.
FORCED="SELECT v FROM t_explain_plan_optimizations WHERE k = 1 SETTINGS force_optimize_projection = 1, optimize_use_projections = 1"
THROWS_AT=0
for n in $(seq 1 $MAX_N); do
    if ! error=$(${CLICKHOUSE_CLIENT} --query "${SETTINGS} EXPLAIN optimizations = $n ${FORCED}" 2>&1 >/dev/null); then
        THROWS_AT=$n
        break
    fi
done
echo "-- with a forced projection, the last N that prints shows the full plan"
echo "$error" | grep -o -m1 'PROJECTION_NOT_USED'
${CLICKHOUSE_CLIENT} <<EOF
${SETTINGS}
SELECT (SELECT ${PLAN} FROM (EXPLAIN actions = 1, optimizations = $((THROWS_AT - 1)) ${FORCED}))
    = (SELECT plan FROM t_explain_plan_optimizations_plans WHERE name = 'projection' AND n = -1);

DROP TABLE t_explain_plan_optimizations_plans;
DROP TABLE t_explain_plan_optimizations_merge;
DROP TABLE t_explain_plan_optimizations_join;
DROP TABLE t_explain_plan_optimizations;
EOF
