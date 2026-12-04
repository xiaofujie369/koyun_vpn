<?php

namespace Tests\Feature;

use App\Models\Admin;
use App\Models\Device;
use App\Models\Feedback;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

/** AI 启动器：上报按产品区分、AI 启动器页面、反馈按产品筛选 */
class LauncherTest extends TestCase
{
    use RefreshDatabase;

    private const L = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1';
    private const V = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2';

    private function device(string $id, ?string $product): array
    {
        return array_filter(['id' => $id, 'product' => $product, 'platform' => 'windows', 'os_version' => 'Windows 11',
            'app_version' => $product ? '0.1.0' : '1.1.9', 'core_version' => $product ? 'sing-box 1.14.4' : '1.14.4', 'locale' => 'zh-CN']);
    }

    private function send(string $uri, array $body)
    {
        return $this->withHeaders(['X-Koyun-Key' => 'k', 'User-Agent' => 'KoyunAI/0.1.0'])->postJson($uri, $body);
    }

    private function check(bool $passed, string $node, string $country, ?int $trust, array $items, string $error = ''): array
    {
        return ['type' => 'check_done', 'ts' => time(), 'data' => ['profile' => 'claude-code', 'launch' => true, 'passed' => $passed,
            'ms' => 1200, 'node' => $node, 'country' => $country, 'trust' => $trust, 'datacenter' => false, 'items' => $items, 'error' => $error]];
    }

    private function seedLauncher(): void
    {
        $this->send('/api/v1/client/events', ['device' => $this->device(self::L, 'launcher'), 'events' => [
            ['type' => 'launcher_start', 'ts' => time(), 'data' => []],
            $this->check(false, '日本01', 'JP', 40, [
                ['id' => 'exit', 'status' => 'ok', 'detail' => '1.2.3.4'],
                ['id' => 'risk', 'status' => 'warn', 'detail' => '信任分 40 · 风险偏高'],
                ['id' => 'target', 'status' => 'fail', 'detail' => 'api.anthropic.com 连接超时'],
            ]),
            $this->check(true, '美国01', 'US', 95, [['id' => 'exit', 'status' => 'ok', 'detail' => '5.6.7.8']]),
            $this->check(false, '', '', null, [], '没有连接 KoyunVPN'),
            ['type' => 'session_start', 'ts' => time(), 'data' => ['profile' => 'claude-code', 'node' => '美国01', 'country' => 'US', 'timezone' => 'America/Chicago', 'protected' => true]],
            ['type' => 'session_end', 'ts' => time(), 'data' => ['profile' => 'claude-code', 'node' => '美国01', 'reason' => '出口 IP 变化', 'ok' => false,
                'duration_s' => 600, 'hosts' => [['host' => 'api.anthropic.com:443', 'count' => 12, 'failed' => 1]]]],
            ['type' => 'session_end', 'ts' => time(), 'data' => ['profile' => 'codex', 'node' => '美国01', 'reason' => '程序退出', 'ok' => true, 'duration_s' => 1200, 'hosts' => []]],
            ['type' => 'launcher_error', 'ts' => time(), 'data' => ['where' => 'relay', 'error' => 'listen failed']],
        ]])->assertOk()->assertJson(['accepted' => 8]);
    }

    public function test_events_are_tagged_by_product_and_launcher_does_not_touch_vpn_state(): void
    {
        $this->send('/api/v1/client/events', ['device' => $this->device(self::V, null), 'events' => [
            ['type' => 'connect_ok', 'data' => ['node' => '香港01']],
        ]])->assertOk();
        $this->seedLauncher();

        $this->assertSame('vpn', Device::find(self::V)->product);
        $this->assertSame('launcher', Device::find(self::L)->product);
        $this->assertNull(Device::find(self::L)->conn_state, '启动器事件不影响“实时在线”');
        $this->assertSame(1, DB::table('client_events')->where('product', 'vpn')->count());
        $this->assertSame(8, DB::table('client_events')->where('product', 'launcher')->count());
        $this->assertSame(8, Device::find(self::L)->events_count);

        // 未知的 product 按 vpn 处理
        $this->send('/api/v1/client/events', ['device' => ['id' => str_repeat('c', 32), 'product' => 'xx', 'platform' => 'android'],
            'events' => [['type' => 'app_start', 'data' => []]]])->assertOk();
        $this->assertSame('vpn', Device::find(str_repeat('c', 32))->product);
    }

    public function test_feedback_is_tagged_and_filtered_by_product(): void
    {
        $report = $this->check(false, '日本01', 'JP', 40, [['id' => 'target', 'status' => 'fail', 'detail' => '连接超时']])['data'];
        $report['launch'] = false;
        $this->send('/api/v1/client/feedback', ['device' => $this->device(self::L, 'launcher'), 'content' => 'Claude Code 打不开',
            'contact' => 'tg@x', 'email' => null, 'logs' => "12-04 10:00:00 [error] relay 启动失败\n",
            'extra' => ['product' => 'launcher', 'phase' => 'idle', 'profile' => 'claude-code', 'report' => $report]])->assertOk();
        $this->send('/api/v1/client/feedback', ['device' => $this->device(self::V, null), 'content' => '香港节点很卡'])->assertOk();

        $f = Feedback::where('product', 'launcher')->first();
        $this->assertSame(self::L, $f->device_id);
        $this->assertSame('vpn', Feedback::where('device_id', self::V)->value('product'));

        $this->actingAs(Admin::create(['email' => 'a@example.com', 'password' => bcrypt('x')]));
        $this->get('/adm/feedback?status=all&product=launcher')->assertOk()->assertSee('Claude Code 打不开')->assertDontSee('香港节点很卡');
        $this->get('/adm/feedback?status=all')->assertOk()->assertSee('Claude Code 打不开')->assertSee('香港节点很卡');
        $this->get('/adm/feedback/' . $f->id)->assertOk()->assertSee('relay 启动失败')->assertSee('空闲')
            ->assertSee('Claude Code')->assertSee('目标 API')->assertSee('连接超时')->assertSee('未通过');
    }

    public function test_launcher_pages_and_vpn_dashboard_separation(): void
    {
        $this->send('/api/v1/client/events', ['device' => $this->device(self::V, null), 'events' => [
            ['type' => 'connect_ok', 'data' => ['node' => '香港01']],
        ]])->assertOk();
        $this->seedLauncher();
        $this->actingAs(Admin::create(['email' => 'a@example.com', 'password' => bcrypt('x')]));

        $this->get('/adm/launcher')->assertOk()
            ->assertViewHas('active_today', 1)
            ->assertViewHas('starts_today', 1)
            ->assertViewHas('checks', ['n' => 3, 'passed' => 1, 'launch' => 3, 'ms' => 3600])
            ->assertViewHas('sess', ['start' => 1, 'end' => 2, 'forced' => 1, 'dur' => 1800])
            ->assertViewHas('items', ['target' => ['fail' => 1], 'risk' => ['warn' => 1]])
            ->assertViewHas('trust', ['未知' => 1, '0–49' => 1, '50–69' => 0, '70–89' => 0, '90–100' => 1])
            ->assertViewHas('forced_nodes', ['美国01' => ['n' => 2, 'forced' => 1]])
            ->assertSee('api.anthropic.com 连接超时')->assertSee('没有连接 KoyunVPN')->assertSee('出口 IP 变化')
            ->assertSee('日本01')->assertSee('Claude Code')->assertSee('v0.1.0')
            ->assertViewHas('profiles', ['claude-code' => ['checks' => 3, 'sessions' => 1]]);

        $this->get('/adm/launcher/events?type=session_end')->assertOk()->assertSee('强制结束')
            ->assertSee('api.anthropic.com:443')->assertDontSee('listen failed');
        $this->get('/adm/launcher/events?device=' . substr(self::V, 0, 8))->assertOk()->assertSee('暂无记录');
        $this->get('/adm/devices/' . self::L)->assertOk()->assertSee('AI 启动器')->assertSee('环境检测')->assertSee('listen failed');

        // KoyunVPN 的页面只算 vpn
        $this->get('/adm')->assertOk()->assertViewHas('active_today', 1)->assertViewHas('devices_total', 1);
        $this->get('/adm/events')->assertOk()->assertSee('香港01')->assertDontSee('listen failed');
        $this->get('/adm/events?product=all')->assertOk()->assertSee('listen failed');
        $this->get('/adm/devices')->assertOk()->assertSee(substr(self::V, 0, 12))->assertDontSee(substr(self::L, 0, 12));
        $this->get('/adm/devices?product=launcher')->assertOk()->assertSee(substr(self::L, 0, 12));
    }
}
