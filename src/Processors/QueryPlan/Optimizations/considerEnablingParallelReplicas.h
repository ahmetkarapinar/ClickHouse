#pragma once

#include <Processors/QueryPlan/QueryPlan.h>
#include <Processors/QueryPlan/Optimizations/QueryPlanOptimizationSettings.h>

namespace DB
{

namespace QueryPlanOptimizations
{

/// Heuristic-based algorithm to decide whether to enable parallel replicas for the given query.
/// Returns whether the plan was replaced with the plan with parallel replicas.
bool considerEnablingParallelReplicas(
    const QueryPlanOptimizationSettings & optimization_settings, QueryPlan::Node & root, QueryPlan & query_plan);

}

}
