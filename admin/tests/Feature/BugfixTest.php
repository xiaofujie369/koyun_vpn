<?php

namespace Tests\Feature;

use App\Models\Admin;
use App\Models\ClientEvent;
use App\Models\Device;
use App\Services\Fmt;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

/** 2026-12-27 检查后台时发现的问题 */
class BugfixTest extends TestCase
{
    use RefreshDatabase;

    private function report(string $id, array $events, string $version, string $platform = 'android')
    {
        return $this->withHeader('X-Koyun-Key', 'k')->postJson('/api/v1/client/events', [
            'device' => ['id' => $id, 'platform' => $platform, 'app_version' => $version], 'events' => $events,
        ])->assertOk();
    }

    private function admin(): void
    {
        $this->actingAs(Admin::create(['email' => 'a@example.com', 'password' => bcrypt('x')]));
    }

    public function test_times_are_beijing_time(): void
    {
        $this->assertSame('Asia/Shanghai', config('app.timezone'));
        $ts = now()->subHour()->timestamp;
        $this->report(str_repeat('a', 32), [['type' => 'connect_ok', 'ts' => $ts, 'data' => ['node' => 'A']]], '1.1.9');
        $this->assertSame($ts, Device::first()->conn_since->timestamp, '客户端时间存取后还是同一时刻');
        $this->assertSame($ts, ClientEvent::first()->happenedAt()->timestamp);
        $this->assertSame(now()->timestamp, ClientEvent::first()->created_at->timestamp, '', );
    }

    public function test_new_version_without_heartbeat_is_not_online_for_72_hours(): void
    {
        $new = str_repeat('b', 32);
        $old = str_repeat('c', 32);
        foreach ([[$new, '1.1.9'], [$old, '1.1.6']] as [$id, $v]) {
            $this->report($id, [['type' => 'connect_ok', 'data' => ['node' => 'A']]], $v);
        }
        $this->assertSame(2, Device::online()->count(), '刚连上都算');
        $this->travel(1)->hours();
        $this->assertSame([$old], Device::online()->pluck('id')->all(), '有心跳的版本 1 小时没心跳就不算在线');
        $this->admin();
        $this->get("/adm/devices/$new")->assertOk()->assertSee('失联')->assertDontSee('推测在线');
        $this->get('/adm')->assertOk()->assertSee('各版本使用体验');
    }

    public function test_reconnect_after_stale_heartbeat_shows_online(): void
    {
        $id = str_repeat('d', 32);
        $this->report($id, [['type' => 'heartbeat', 'data' => ['node' => 'A']]], '1.1.9');
        $this->travel(3)->hours();
        $this->assertSame(0, Device::online()->count());
        $this->report($id, [['type' => 'connect_ok', 'data' => ['node' => 'A']]], '1.1.9');
        $this->assertSame(1, Device::online()->count());
    }

    public function test_array_query_does_not_crash(): void
    {
        $this->admin();
        foreach (['devices?q[]=1', 'devices?platform[]=1', 'events?type[]=x', 'events?q[]=x', 'feedback?q[]=1&status[]=1', 'online?node[]=1', 'launcher?days[]=1', 'launcher/events?device[]=1'] as $u) {
            $this->get("/adm/$u")->assertOk();
        }
    }

    public function test_versions_sorted_and_long_duration(): void
    {
        foreach (['1.1.9', '1.1.10', '1.1.2'] as $i => $v) {
            $this->report(str_repeat((string) $i, 32), [['type' => 'disconnect', 'data' => ['duration_s' => 90061]]], $v);
        }
        $this->assertSame(['1.1.10', '1.1.9', '1.1.2'], Device::versions()->all());
        $this->assertSame('25:01:01', Fmt::duration(90061));
        $this->admin();
        $this->get('/adm/events')->assertOk()->assertSee('25:01:01');
    }

    public function test_dashboard_experience_and_rescue(): void
    {
        $id = str_repeat('e', 32);
        $this->report($id, [
            ['type' => 'connect_ok', 'data' => ['node' => 'auto', 'ms' => 16000]],
            ['type' => 'connect_ok', 'data' => ['node' => '日本', 'ms' => 1700, 'fakeip' => true]],
            ['type' => 'core_recover', 'data' => ['reason' => 'process_died']],
            ['type' => 'node_rescue', 'data' => ['from' => '日本', 'node' => '香港']],
        ], '1.1.10');
        $this->admin();
        $this->get('/adm')->assertOk()->assertSee('16 秒')->assertSee('1.7 秒');
        $this->get('/adm/events')->assertOk()->assertSee('增强模式')->assertSee('日本 → 香港');
    }

    public function test_update_manifest_round_trip(): void
    {
        $this->admin();
        $m = ['version' => '1.1.11', 'files' => ['windows' => ['sha256' => 'ab', 'sig' => 'x+/=']]];
        $this->post('/adm/settings', ['enabled' => 1, 'version' => '1.1.11', 'manifest' => '{坏的'])->assertSessionHasErrors('manifest');
        $this->post('/adm/settings', ['enabled' => 1, 'version' => '1.1.11', 'manifest' => json_encode($m)])->assertSessionHasNoErrors();
        $this->withHeader('X-Koyun-Key', 'k')->get('/api/v1/client/config')->assertOk()->assertJson(['latest' => ['manifest' => $m]]);
        $this->get('/adm/settings')->assertOk()->assertSee('1.1.11');
    }
}
