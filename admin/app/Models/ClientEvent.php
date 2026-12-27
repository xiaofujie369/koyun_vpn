<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Model;

class ClientEvent extends Model
{
    protected $table = 'client_events';
    public const UPDATED_AT = null;
    protected $guarded = [];
    protected $casts = ['data' => 'array', 'created_at' => 'datetime'];

    /** 事件类型中文名 */
    public const TYPES = [
        'app_start' => '启动',
        'connect_ok' => '连接成功',
        'connect_fail' => '连接失败',
        'disconnect' => '断开',
        'crash' => '崩溃',
        'core_exit' => '内核退出',
        'core_recover' => '自动恢复',
        'node_unreachable' => '节点不通',
        'proxy_guard' => '代理被改回',
        'net_reset' => '网络切换',
        'node_rescue' => '一键换节点',
    ];

    /** AI 启动器的事件类型 */
    public const LAUNCHER_TYPES = [
        'launcher_start' => '启动器打开',
        'check_done' => '环境检测',
        'session_start' => '会话开始',
        'session_end' => '会话结束',
        'launcher_error' => '启动器错误',
    ];

    /** AI 启动器的程序（profile） */
    public const PROFILES = ['claude-code' => 'Claude Code', 'codex' => 'Codex', 'claude-desktop' => 'Claude 桌面版', 'browser' => 'AI 浏览器', 'custom' => '自定义'];

    /** AI 启动器的检测项（items.id） */
    public const CHECK_ITEMS = [
        'exit' => '出口 IP', 'risk' => 'IP 质量', 'region' => '地区', 'target' => '目标 API', 'ipv6' => 'IPv6',
        'node' => '节点', 'exe' => '程序路径', 'firewall' => '防火墙', 'project' => '项目目录', 'tz' => '时区', 'running' => '程序已在运行',
    ];

    public static function typeName(string $t): string
    {
        return self::TYPES[$t] ?? self::LAUNCHER_TYPES[$t] ?? $t;
    }

    /** 连接失败原因（1.1.7 起 App 上报 kind） */
    public const FAIL_KINDS = [
        'nodeUnreachable' => '节点连不通（可能被封）',
        'tunAdapter' => 'TUN 网卡创建失败',
        'macNotAdmin' => 'Mac 非管理员账号',
    ];

    /** 事件实际发生的时间（App 攒着上报，created_at 是收到的时间）；客户端时间明显不对时用收到的时间 */
    public function happenedAt()
    {
        $c = $this->created_at;
        if (! $this->ts || ! $c) return $c;
        $t = \Illuminate\Support\Carbon::createFromTimestamp((int) $this->ts, config('app.timezone'));
        return $t->between($c->copy()->subDays(30), $c->copy()->addMinutes(10)) ? $t : $c;
    }

    public function device()
    {
        return $this->belongsTo(Device::class, 'device_id');
    }
}
