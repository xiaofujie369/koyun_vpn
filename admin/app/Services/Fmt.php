<?php

namespace App\Services;

class Fmt
{
    /** 时长 HH:MM:SS，超过 24 小时继续累加（gmdate 会从 0 重新开始） */
    public static function duration($s): string
    {
        $s = max(0, (int) $s);
        return sprintf('%02d:%02d:%02d', intdiv($s, 3600), intdiv($s, 60) % 60, $s % 60);
    }

    public static function speed(?int $bps): string
    {
        $b = (float) ($bps ?? 0);
        foreach (['B', 'KB', 'MB', 'GB'] as $u) {
            if ($b < 1024 || $u === 'GB') return ($u === 'B' ? (int) $b : round($b, 1)) . " $u/s";
            $b /= 1024;
        }
        return '';
    }
}
