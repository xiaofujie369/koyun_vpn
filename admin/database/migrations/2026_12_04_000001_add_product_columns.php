<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

// 区分产品：vpn = KoyunVPN App（原有数据都是它），launcher = Koyun AI 启动器
return new class extends Migration
{
    public function up(): void
    {
        Schema::table('devices', function (Blueprint $t) {
            $t->string('product', 16)->default('vpn')->index();
        });
        Schema::table('client_events', function (Blueprint $t) {
            $t->string('product', 16)->default('vpn');
            $t->index(['product', 'type', 'created_at']);
        });
        Schema::table('feedback', function (Blueprint $t) {
            $t->string('product', 16)->default('vpn')->index();
        });
    }

    public function down(): void
    {
        Schema::table('feedback', function (Blueprint $t) {
            $t->dropIndex(['product']);
            $t->dropColumn('product');
        });
        Schema::table('client_events', function (Blueprint $t) {
            $t->dropIndex(['product', 'type', 'created_at']);
            $t->dropColumn('product');
        });
        Schema::table('devices', function (Blueprint $t) {
            $t->dropIndex(['product']);
            $t->dropColumn('product');
        });
    }
};
