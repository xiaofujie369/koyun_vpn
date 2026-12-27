@extends('admin.layout')
@section('title', 'AI 启动器')
@section('content')
@php($E = \App\Models\ClientEvent::class)
@php($rateTag = fn ($ok, $n) => $n ? '<span class="tag '.(($r = round($ok*100/$n)) >= 90 ? 't-ok' : ($r >= 70 ? 't-warn' : 't-bad')).'">'.$r.'%</span>' : '—')
<h1>AI 启动器</h1>
<p class="desc">Koyun AI 启动器（User-Agent KoyunAI/版本）上报的数据，每 2 分钟更新一次（本次 {{ $generated_at }}）。@if($tests)已排除 {{ $tests }} 台测试机。@endif
  <a href="{{ route('admin.launcher.events') }}">事件 / 会话列表 →</a> · <a href="{{ route('admin.feedback', ['product'=>'launcher','status'=>'all']) }}">启动器反馈 →</a></p>
<form class="filters">
  @foreach([1=>'今天',7=>'近 7 天',30=>'近 30 天'] as $k=>$v)
    <a class="btn {{ $days===$k?'':'light' }}" href="{{ route('admin.launcher', ['days'=>$k]) }}">{{ $v }}</a>
  @endforeach
  <span class="muted">下面的检测、会话统计按所选时间段</span>
</form>

<div class="grid g4">
  <div class="card stat"><div class="k">活跃设备</div><div class="v">{{ $active_today }}</div><div class="s">今日 · 近 7 天 {{ $active_7d }} · 共 {{ $devices_total }} 台</div></div>
  <div class="card stat"><div class="k">启动次数</div><div class="v">{{ $starts_range }}</div><div class="s">所选时间段 · 今日 {{ $starts_today }}</div></div>
  <div class="card stat"><div class="k">环境检测通过率</div>
    <div class="v">{!! $checks['n'] ? $rateTag($checks['passed'], $checks['n']) : '—' !!}</div>
    <div class="s">检测 {{ $checks['n'] }} 次（检测并启动 {{ $checks['launch'] }}）· 通过 {{ $checks['passed'] }} · 平均 {{ $checks['n'] ? round($checks['ms']/$checks['n']) : 0 }} ms</div></div>
  <div class="card stat"><div class="k">会话</div><div class="v">{{ $sess['start'] }}</div>
    <div class="s">结束 {{ $sess['end'] }} · 平均 {{ $sess['end'] ? \App\Services\Fmt::duration(intdiv($sess['dur'], $sess['end'])) : '—' }} ·
      强制结束 {{ $sess['forced'] }}（{{ $sess['end'] ? round($sess['forced']*100/$sess['end']) : 0 }}%）</div></div>
</div>

<div class="grid g2" style="margin-top:14px">
  <div class="card"><h2>版本分布（近 30 天活跃）</h2>
    @php($vt = max(1, $versions->sum()))
    @forelse($versions as $k => $c)
      <div class="row" style="margin-bottom:8px"><div style="width:80px">v{{ $k ?: '?' }}</div><div class="bar" style="flex:1"><i style="width:{{ round($c*100/$vt) }}%"></i></div><div class="right" style="width:70px">{{ $c }}（{{ round($c*100/$vt) }}%）</div></div>
    @empty <p class="muted">暂无数据</p> @endforelse
  </div>
  <div class="card"><h2>各程序使用量</h2>
    <table><tr><th>程序</th><th class="right">检测</th><th class="right">会话</th></tr>
      @forelse($profiles as $k => $p)
        <tr><td>{{ $E::PROFILES[$k] ?? $k }}</td><td class="right">{{ $p['checks'] ?? 0 }}</td><td class="right">{{ $p['sessions'] ?? 0 }}</td></tr>
      @empty <tr><td colspan="3" class="muted">暂无数据</td></tr> @endforelse
    </table>
  </div>
</div>

<div class="grid g2" style="margin-top:14px">
  <div class="card"><h2>检测项失败 / 警告次数</h2>
    <table><tr><th>检测项</th><th class="right">失败</th><th class="right">警告</th></tr>
      @forelse($items as $k => $c)
        <tr><td>{{ $E::CHECK_ITEMS[$k] ?? $k }} <span class="muted mono">{{ $k }}</span></td><td class="right">@if($c['fail'] ?? 0)<span class="tag t-bad">{{ $c['fail'] }}</span>@else 0 @endif</td><td class="right">{{ $c['warn'] ?? 0 }}</td></tr>
      @empty <tr><td colspan="3" class="muted">没有失败或警告</td></tr> @endforelse
    </table>
  </div>
  <div class="card"><h2>信任分分布</h2>
    @php($tt = max(1, array_sum($trust)))
    @foreach($trust as $k => $c)
      <div class="row" style="margin-bottom:8px"><div style="width:80px">{{ $k }}</div><div class="bar" style="flex:1"><i style="width:{{ round($c*100/$tt) }}%"></i></div><div class="right" style="width:70px">{{ $c }}（{{ round($c*100/$tt) }}%）</div></div>
    @endforeach
    <p class="muted" style="margin-bottom:0">低于 50 启动器提示“风险偏高”；未知 = IP 质量查询失败或检测前就失败</p>
  </div>
</div>

<div class="card" style="margin-top:14px"><h2>检测失败详情排行</h2>
  <table><tr><th style="width:120px">检测项</th><th>详情</th><th class="right" style="width:80px">次数</th></tr>
    @forelse($details as $k => $c)
      @php([$id, $detail] = explode("\t", $k, 2))
      <tr><td><span class="tag t-bad">{{ $E::CHECK_ITEMS[$id] ?? $id }}</span></td><td class="mono">{{ $detail ?: '（无详情）' }}</td><td class="right">{{ $c }}</td></tr>
    @empty <tr><td colspan="3" class="muted">没有失败</td></tr> @endforelse
    @foreach($check_errors as $e => $c)
      <tr><td><span class="tag t-bad">检测前失败</span></td><td class="mono">{{ $e }}</td><td class="right">{{ $c }}</td></tr>
    @endforeach
  </table>
</div>

<div class="grid g2" style="margin-top:14px">
  <div class="card"><h2>按出口国家的通过率</h2>
    <table><tr><th>国家</th><th class="right">检测</th><th class="right">通过</th><th class="right">通过率</th></tr>
      @forelse($countries as $k => $c)
        <tr><td>{{ $k }}</td><td class="right">{{ $c['n'] }}</td><td class="right">{{ $c['ok'] }}</td><td class="right">{!! $rateTag($c['ok'], $c['n']) !!}</td></tr>
      @empty <tr><td colspan="4" class="muted">暂无数据</td></tr> @endforelse
    </table>
  </div>
  <div class="card"><h2>按节点的通过率</h2>
    <table><tr><th>节点</th><th class="right">检测</th><th class="right">通过</th><th class="right">通过率</th></tr>
      @forelse($nodes as $k => $c)
        <tr><td>{{ $k }}</td><td class="right">{{ $c['n'] }}</td><td class="right">{{ $c['ok'] }}</td><td class="right">{!! $rateTag($c['ok'], $c['n']) !!}</td></tr>
      @empty <tr><td colspan="4" class="muted">暂无数据</td></tr> @endforelse
    </table>
  </div>
</div>

<div class="grid g2" style="margin-top:14px">
  <div class="card"><h2>会话结束原因</h2>
    <table><tr><th>原因</th><th class="right">次数</th><th class="right">其中强制结束</th></tr>
      @forelse($reasons as $k => $c)
        <tr><td>{{ $k }}</td><td class="right">{{ $c['n'] }}</td><td class="right">@if($c['forced'])<span class="tag t-warn">{{ $c['forced'] }}</span>@else 0 @endif</td></tr>
      @empty <tr><td colspan="3" class="muted">暂无数据</td></tr> @endforelse
    </table>
  </div>
  <div class="card"><h2>各节点强制结束次数</h2>
    <table><tr><th>节点</th><th class="right">会话结束</th><th class="right">强制结束</th><th class="right">占比</th></tr>
      @forelse($forced_nodes as $k => $c)
        <tr><td>{{ $k }}</td><td class="right">{{ $c['n'] }}</td><td class="right">{{ $c['forced'] }}</td><td class="right">{{ round($c['forced']*100/$c['n']) }}%</td></tr>
      @empty <tr><td colspan="4" class="muted">没有强制结束的会话</td></tr> @endforelse
    </table>
  </div>
</div>
@endsection
