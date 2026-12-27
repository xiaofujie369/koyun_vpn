@php($st = $d->conn_state)
@if($st === 'connected')
  @if($d->online_confirmed)<span class="tag t-ok">在线</span>
  @elseif($d->heartbeat_at === null && $d->conn_changed_at && $d->conn_changed_at->gte(\App\Services\ConnState::guessSince($d->app_version)))<span class="tag t-warn" title="还没收到心跳，根据最后一次连接事件推测">推测在线</span>
  @else<span class="tag" title="很久没有心跳：多半已断开；1.1.10 起的安卓版也可能是界面被系统关了、VPN 仍在后台运行">失联</span>@endif
@elseif($st === 'failed')<span class="tag t-bad">连接失败</span>
@elseif($st === 'disconnected')<span class="tag">已断开</span>
@else<span class="muted">—</span>@endif
