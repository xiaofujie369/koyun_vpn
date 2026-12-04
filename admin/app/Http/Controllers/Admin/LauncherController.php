<?php

namespace App\Http\Controllers\Admin;

use App\Http\Controllers\Controller;
use App\Models\ClientEvent;
use App\Models\Device;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Cache;
use Illuminate\Support\Facades\DB;

/** Koyun AI 启动器：概览、检测失败分析、会话结束原因、事件列表 */
class LauncherController extends Controller
{
    public function index(Request $request)
    {
        $days = in_array((int) $request->query('days'), [1, 7, 30]) ? (int) $request->query('days') : 7;
        // 统计结果缓存 2 分钟，和仪表盘一样
        $s = Cache::remember("koyun_launcher_$days", 120, fn () => $this->stats($days));
        return view('admin.launcher', $s + ['days' => $days]);
    }

    public function events(Request $request)
    {
        $q = ClientEvent::where('product', 'launcher');
        if ($t = $request->query('type')) $q->where('type', $t);
        if ($d = trim((string) $request->query('device'))) $q->where('device_id', 'like', "$d%");
        if ($date = $request->query('date')) $q->whereDate('created_at', $date);
        $events = $q->orderByDesc('id')->paginate(50)->withQueryString();
        return view('admin.launcher_events', ['events' => $events, 'types' => ClientEvent::LAUNCHER_TYPES]);
    }

    private function stats(int $days): array
    {
        $today = now()->startOfDay();
        $since = $days === 1 ? $today : now()->subDays($days);
        $tests = DB::table('devices')->where('is_test', true)->pluck('id');
        $ev = fn () => DB::table('client_events')->where('product', 'launcher')->whereNotIn('device_id', $tests);
        $active = fn ($t) => $ev()->where('created_at', '>=', $t)->distinct()->count('device_id');
        $starts = fn ($t) => $ev()->where('type', 'launcher_start')->where('created_at', '>=', $t)->count();

        // data 里有数组（items / hosts），MySQL 5.7 不好用 SQL 展开，逐条在 PHP 里汇总
        $str = fn ($v, $len = 160) => is_scalar($v) ? mb_substr((string) $v, 0, $len) : '';
        $checks = ['n' => 0, 'passed' => 0, 'launch' => 0, 'ms' => 0];
        $items = $details = $errors = $countries = $nodes = $profiles = $reasons = $forcedNodes = [];
        $trust = ['未知' => 0, '0–49' => 0, '50–69' => 0, '70–89' => 0, '90–100' => 0];
        $sess = ['start' => 0, 'end' => 0, 'forced' => 0, 'dur' => 0];
        $rows = $ev()->whereIn('type', ['check_done', 'session_start', 'session_end'])->where('created_at', '>=', $since)
            ->select('id', 'type', 'data');
        foreach ($rows->lazyById(2000) as $r) {
            $d = json_decode((string) $r->data, true) ?: [];
            $profile = $str($d['profile'] ?? '') ?: '（未知）';
            $node = $str($d['node'] ?? '') ?: '（未知）';
            if ($r->type === 'check_done') {
                $ok = ! empty($d['passed']);
                $checks['n']++;
                $checks['passed'] += $ok;
                $checks['launch'] += ! empty($d['launch']);
                $checks['ms'] += (int) ($d['ms'] ?? 0);
                $profiles[$profile]['checks'] = ($profiles[$profile]['checks'] ?? 0) + 1;
                $country = $str($d['country'] ?? '') ?: '（未知）';
                $countries[$country]['n'] = ($countries[$country]['n'] ?? 0) + 1;
                $countries[$country]['ok'] = ($countries[$country]['ok'] ?? 0) + $ok;
                $nodes[$node]['n'] = ($nodes[$node]['n'] ?? 0) + 1;
                $nodes[$node]['ok'] = ($nodes[$node]['ok'] ?? 0) + $ok;
                $t = $d['trust'] ?? null;
                $trust[! is_numeric($t) ? '未知' : ($t < 50 ? '0–49' : ($t < 70 ? '50–69' : ($t < 90 ? '70–89' : '90–100')))]++;
                if ($e = $str($d['error'] ?? '')) $errors[$e] = ($errors[$e] ?? 0) + 1;
                foreach (is_array($d['items'] ?? null) ? $d['items'] : [] as $it) {
                    $st = is_array($it) ? ($it['status'] ?? '') : '';
                    if (! in_array($st, ['fail', 'warn'], true)) continue;
                    $id = $str($it['id'] ?? '', 32);
                    $items[$id][$st] = ($items[$id][$st] ?? 0) + 1;
                    if ($st === 'fail') {
                        $k = $id . "\t" . $str($it['detail'] ?? '');
                        $details[$k] = ($details[$k] ?? 0) + 1;
                    }
                }
            } elseif ($r->type === 'session_start') {
                $sess['start']++;
                $profiles[$profile]['sessions'] = ($profiles[$profile]['sessions'] ?? 0) + 1;
            } else {
                $forced = ! ($d['ok'] ?? true);
                $sess['end']++;
                $sess['forced'] += $forced;
                $sess['dur'] += max(0, (int) ($d['duration_s'] ?? 0));
                $reason = $str($d['reason'] ?? '') ?: '（未填写）';
                $reasons[$reason]['n'] = ($reasons[$reason]['n'] ?? 0) + 1;
                $reasons[$reason]['forced'] = ($reasons[$reason]['forced'] ?? 0) + $forced;
                $forcedNodes[$node]['n'] = ($forcedNodes[$node]['n'] ?? 0) + 1;
                $forcedNodes[$node]['forced'] = ($forcedNodes[$node]['forced'] ?? 0) + $forced;
            }
        }
        $top = fn (array $a, string $by, int $n = 15) => collect($a)->sortByDesc($by)->take($n)->all();
        uasort($items, fn ($a, $b) => [$b['fail'] ?? 0, $b['warn'] ?? 0] <=> [$a['fail'] ?? 0, $a['warn'] ?? 0]);
        arsort($details);
        arsort($errors);

        return [
            'active_today' => $active($today),
            'active_7d' => $active(now()->subDays(7)),
            'devices_total' => Device::where('product', 'launcher')->real()->count(),
            'starts_today' => $starts($today),
            'starts_range' => $starts($since),
            'checks' => $checks,
            'sess' => $sess,
            'versions' => Device::where('product', 'launcher')->real()->where('last_seen_at', '>=', now()->subDays(30))
                ->selectRaw('app_version k, COUNT(*) c')->groupBy('app_version')->orderByDesc('c')->limit(8)->pluck('c', 'k'),
            'profiles' => $top($profiles, 'checks', 10),
            'items' => $items,
            'details' => array_slice($details, 0, 15, true),
            'check_errors' => array_slice($errors, 0, 10, true),
            'countries' => $top($countries, 'n'),
            'nodes' => $top($nodes, 'n'),
            'trust' => $trust,
            'reasons' => $top($reasons, 'n'),
            'forced_nodes' => collect($forcedNodes)->filter(fn ($x) => $x['forced'] > 0)->sortByDesc('forced')->take(15)->all(),
            'tests' => $tests->count(),
            'generated_at' => now()->format('H:i:s'),
        ];
    }
}
