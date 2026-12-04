{{-- AI 启动器的一次环境检测（check_done 事件 / 反馈里的 report） --}}
@php($pf = $d['profile'] ?? '')
{{ \App\Models\ClientEvent::PROFILES[$pf] ?? $pf }} · {{ !empty($d['launch']) ? '检测并启动' : '只检测' }} ·
<b style="color:var(--{{ !empty($d['passed']) ? 'ok' : 'bad' }})">{{ !empty($d['passed']) ? '通过' : '未通过' }}</b>
· {{ $d['node'] ?? '' }} · {{ $d['country'] ?? '' }} · 信任分 {{ $d['trust'] ?? '—' }}@if(isset($d['datacenter'])) · {{ $d['datacenter'] ? '机房 IP' : '非机房 IP' }}@endif · {{ $d['ms'] ?? '?' }} ms
@if(!empty($d['error']))<br><span style="color:var(--bad)">{{ \Illuminate\Support\Str::limit($d['error'], 300) }}</span>@endif
@foreach(($d['items'] ?? []) as $it)@if(is_array($it) && ($it['status'] ?? 'ok') !== 'ok')<br><span class="tag {{ ($it['status'] ?? '')==='fail' ? 't-bad' : 't-warn' }}">{{ \App\Models\ClientEvent::CHECK_ITEMS[$it['id'] ?? ''] ?? ($it['id'] ?? '') }}</span> {{ \Illuminate\Support\Str::limit($it['detail'] ?? '', 200) }}@endif @endforeach
