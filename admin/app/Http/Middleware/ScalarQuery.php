<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;

/** 后台页面的筛选参数都应该是单个值；?q[]=1 这种数组写法直接忽略，否则页面会报 500 */
class ScalarQuery
{
    public function handle(Request $request, Closure $next)
    {
        foreach ($request->query->all() as $k => $v) {
            if (is_array($v)) $request->query->remove($k);
        }
        return $next($request);
    }
}
