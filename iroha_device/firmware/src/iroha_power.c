/*
 * 深い眠り（電源を切る。2026-12-25）。
 *
 * パソコンとつながっていない状態が DEEP_SLEEP_AFTER_MS（15 分）続き、そのあいだキーも押されず、USB の電源も無ければ、
 * ZMK の深い眠りと同じ手順（activity.c）で電源を切る。キー（kscan の wakeup-source）を押すと起動し直す。
 * 起動してからつながるまで（1〜2 秒）は録音できないので、深い眠りから起こしたキーの声は入らない。
 *
 * つながっている間は深い眠りにしない（キーを押してすぐ話せるようにする。ユーザの指定）。つながっている間の待機は
 * LED を消した状態（iroha_led.c）で、接続は ZMK の条件（間隔 15ms・latency 22）のまま。
 * ZMK 自身の「キーを押さない時間」での深い眠りは iroha_mic.conf の CONFIG_ZMK_IDLE_SLEEP_TIMEOUT で事実上止めてある。
 */
#include <zephyr/kernel.h>
#include <zephyr/init.h>
#include <zephyr/sys/poweroff.h>
#include <zephyr/logging/log.h>

#include <zmk/activity.h>
#include <zmk/ble.h>
#include <zmk/pm.h>
#include <zmk/events/activity_state_changed.h>

LOG_MODULE_REGISTER(iroha_power, LOG_LEVEL_INF);

#define DEEP_SLEEP_AFTER_MS (15 * 60 * 1000)
#define CHECK_MS 10000

bool is_usb_power_present(void); /* zmk/app/src/activity.c（ヘッダに無い） */

static int64_t alone_since; /* つながらず・キーも押されず・USB も無い状態になった時刻。0 = その状態でない */

static void check(struct k_work *work);
static K_WORK_DELAYABLE_DEFINE(check_work, check);

static void check(struct k_work *work) {
    bool alone = !zmk_ble_active_profile_is_connected() && zmk_activity_get_state() != ZMK_ACTIVITY_ACTIVE &&
                 !is_usb_power_present();
    int64_t now = k_uptime_get();
    if (!alone) {
        alone_since = 0;
    } else if (alone_since == 0) {
        alone_since = now;
        LOG_INF("つながっていない。%d 分続けば電源を切る", DEEP_SLEEP_AFTER_MS / 60000);
    } else if (now - alone_since >= DEEP_SLEEP_AFTER_MS) {
        LOG_INF("つながらないまま %d 分たったので電源を切る", DEEP_SLEEP_AFTER_MS / 60000);
        /* iroha_led.c はこの知らせで LED を消す */
        raise_zmk_activity_state_changed((struct zmk_activity_state_changed){.state = ZMK_ACTIVITY_SLEEP});
        if (zmk_pm_suspend_devices() < 0) {
            LOG_ERR("機器を止められなかったので電源を切らない");
            zmk_pm_resume_devices();
            alone_since = now;
        } else {
            sys_poweroff();
        }
    }
    k_work_schedule(&check_work, K_MSEC(CHECK_MS));
}

static int init(void) {
    k_work_schedule(&check_work, K_MSEC(CHECK_MS));
    return 0;
}
SYS_INIT(init, APPLICATION, 92);
