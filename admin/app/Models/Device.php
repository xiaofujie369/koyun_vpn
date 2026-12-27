<?php

namespace App\Models;

use App\Services\ConnState;
use Illuminate\Database\Eloquent\Model;

class Device extends Model
{
    public $incrementing = false;
    protected $keyType = 'string';
    public $timestamps = false;
    protected $guarded = [];
    protected $casts = [
        'first_seen_at' => 'datetime', 'last_seen_at' => 'datetime', 'conn_since' => 'datetime',
        'conn_changed_at' => 'datetime', 'heartbeat_at' => 'datetime', 'conn_tun' => 'boolean', 'is_test' => 'boolean',
    ];

    /** 产品：vpn = KoyunVPN App，launcher = Koyun AI 启动器（device.product，不带视为 vpn） */
    public const PRODUCTS = ['vpn' => 'KoyunVPN', 'launcher' => 'AI 启动器'];

    public static function productOf($d): string
    {
        $p = is_array($d) ? ($d['product'] ?? null) : null;
        return is_string($p) && isset(self::PRODUCTS[$p]) ? $p : 'vpn';
    }

    public function scopeVpn($q)
    {
        return $q->where('product', 'vpn');
    }

    /** 统计时排除测试机（CI 等） */
    public function scopeReal($q)
    {
        return $q->where('is_test', false);
    }

    /** 实时在线：有新鲜心跳（1.1.8+），或旧版最后一次连接事件是“连接成功”且不太久 */
    public function scopeOnline($q)
    {
        // 有心跳的版本（1.1.8+）超时没有心跳就是断了，不能再按旧版“推测 72 小时”
        $modern = self::query()->distinct()->pluck('app_version')->filter(fn ($v) => ConnState::hasHeartbeat($v))->values();
        return $q->where('conn_state', 'connected')->where(fn ($w) => $w
            ->where('heartbeat_at', '>=', now()->subMinutes(ConnState::HEARTBEAT_FRESH_MIN))
            ->orWhere(fn ($x) => $x->whereNull('heartbeat_at')->where(fn ($y) => $y
                ->where('conn_changed_at', '>=', now()->subMinutes(ConnState::FIRST_HEARTBEAT_MIN))
                ->orWhere(fn ($z) => $z->where('conn_changed_at', '>=', now()->subHours(ConnState::LEGACY_MAX_HOURS))
                    ->where(fn ($v) => $v->whereNull('app_version')->orWhereNotIn('app_version', $modern))))));
    }

    /** 这台设备的在线状态是心跳确认的，还是旧版推测的 */
    public function getOnlineConfirmedAttribute(): bool
    {
        return $this->heartbeat_at !== null
            && $this->heartbeat_at->gte(now()->subMinutes(ConnState::HEARTBEAT_FRESH_MIN));
    }

    /** 出现过的 App 版本，新的在前（按版本号大小排，1.1.10 > 1.1.9） */
    public static function versions()
    {
        return self::distinct()->pluck('app_version')->filter()->sort(fn ($a, $b) => version_compare($b, $a))->values();
    }

    public function events()
    {
        return $this->hasMany(ClientEvent::class, 'device_id');
    }

    public function feedback()
    {
        return $this->hasMany(Feedback::class, 'device_id');
    }
}
