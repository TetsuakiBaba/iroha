/*
 * 本体の LED（XIAO の RGB LED）で状態を知らせる（2026-12-25 に、Apple の製品の表示に合わせて見直した）。
 *
 *   1 聞き取り中（録音している間）         赤の点灯
 *   2 パソコンとつながっていない           白の点滅（キーを押す・切れる・起動から 30 秒）
 *   3 充電中                               橙の点灯
 *   4 充電完了（USB の電源があり充電していない） 緑の点灯
 *   5 電池の残りが 10% 以下                橙の点滅（キーを押す・つながるから 5 秒）
 *   6 パソコンとつながっている             緑の点灯（キーを押す・つながるから 5 秒）
 *   7 それ以外                             消灯
 *
 * 上ほど優先する（1 つの LED なので同時には出さない）。方針:
 *   - 充電中は橙、完了は緑（MagSafe と同じ）
 *   - 点滅は、対応が要るとき（つながっていない・電池が少ない）だけ
 *   - ふだんは数秒だけ見せて消す（AirPods のケースと同じ）
 * 橙は赤と緑を同時に点けるだけ。白は 3 色を同時に点けると紫に見えたので（2026-12-25、実機）、赤と青を点ける時間を
 * 減らして弱める（white_mix。1ms ごとのタイマーで、点いている 0.2 秒の間だけ動かす）。
 *
 * 時間で消えるので、浅い眠り（ZMK の idle）は見ない。点滅も時間切れ待ちも無ければ見回りを 1 秒ごとにする。
 * Bluetooth の接続は切らないので、消えていてもキーを押せばすぐ録音が始まる。深い眠りは iroha_power.c（消してから眠る）。
 * 電池の残りは ZMK が 60 秒ごとに読む値（zmk_battery_state_of_charge）を使う。
 *
 * 充電中: XIAO の充電の IC（BQ25101）の CHG は P0.17 につながっていて、充電している間 Low になる
 * （Zephyr の XIAO nRF52840 Plus の資料・Seeed のフォーラム）。CHG はオープンドレインなので内蔵のプルアップで読む
 * （プルアップなしの入力にすると USB を外したとき浮いて電流が増えたという報告がある）。電池が無いと充電の IC は
 * 充電を始めては止めるのを繰り返すので、同じ値が CHARGE_STABLE_MS 続いたときだけ充電中・充電完了とみなす
 * （それまではどちらも出さない）。USB の電源は nRF52840 の VBUS の検出で見る（充電器だけにつないだときも分かる）。
 * ケースの穴は RGB の LED の上にしかなく、XIAO の充電の LED は外から見えない。
 */
#include <zephyr/kernel.h>
#include <zephyr/init.h>
#include <zephyr/drivers/gpio.h>
#include <hal/nrf_power.h>

#include <zmk/ble.h>
#include <zmk/battery.h>
#include <zmk/event_manager.h>
#include <zmk/events/activity_state_changed.h>
#include <zmk/events/position_state_changed.h>

#include "iroha_led.h"

#include <zephyr/logging/log.h>
LOG_MODULE_REGISTER(iroha_led, LOG_LEVEL_INF);

#define LOW_BATTERY_PERCENT 10
#define TICK_MS 100
#define SLOW_TICK_MS 1000
#define BLINK_PERIOD_MS 1000
#define BLINK_ON_MS 200
#define CHARGE_STABLE_MS 2000
#define PAIRING_MS 1000
#define SHOW_MS 5000          /* つながっている・電池が少ない、を見せる時間 */
#define UNCONNECTED_MS 30000  /* つながっていない、を見せる時間 */

static const struct gpio_dt_spec red = GPIO_DT_SPEC_GET(DT_ALIAS(led0), gpios);
static const struct gpio_dt_spec green = GPIO_DT_SPEC_GET(DT_ALIAS(led1), gpios);
static const struct gpio_dt_spec blue = GPIO_DT_SPEC_GET(DT_ALIAS(led2), gpios);
static const struct gpio_dt_spec chg = {
    .port = DEVICE_DT_GET(DT_NODELABEL(gpio0)), .pin = 17, .dt_flags = GPIO_ACTIVE_LOW};

enum { RED = 4, GREEN = 2, BLUE = 1, ORANGE = RED | GREEN, WHITE = RED | GREEN | BLUE };

static atomic_t listening;
static atomic_t sleeping;
static atomic_t shown_from;  /* 見せ始めた時刻（k_uptime_get_32）。キー・録音の終わり・接続の変化で進める */
static atomic_t pairing;     /* 登録を消した直後（見せ始めから PAIRING_MS のあいだ白の点灯） */
static bool was_connected;
static bool was_usb;
static bool chg_low;
static uint32_t chg_since; /* CHG が今の値になった時刻 */

/* 白の混ぜ方: 赤・緑・青を MIX_STEPS（8ms）のうち何 ms 点けるか（4 種類を並べてユーザが選んだ） */
#define MIX_STEPS 8
static const uint8_t white_mix[3] = {4, 8, 3};
static bool mixing;

static void mix_step(struct k_timer *timer) {
    static uint8_t step;
    step = (step + 1) % MIX_STEPS;
    gpio_pin_set_dt(&red, step < white_mix[0]);
    gpio_pin_set_dt(&green, step < white_mix[1]);
    gpio_pin_set_dt(&blue, step < white_mix[2]);
}
static K_TIMER_DEFINE(mix_timer, mix_step, NULL);

static void mix(bool on) {
    if (on == mixing) {
        return;
    }
    mixing = on;
    if (on) {
        k_timer_start(&mix_timer, K_NO_WAIT, K_MSEC(1));
    } else {
        k_timer_stop(&mix_timer);
    }
}

static void tick(struct k_work *work);
static K_WORK_DELAYABLE_DEFINE(tick_work, tick);

/* LED を今の状態に合わせる。時間で変わる表示（点滅・時間切れ待ち）なら true */
static bool show(void) {
    uint32_t now = k_uptime_get_32();
    uint32_t age = now - (uint32_t)atomic_get(&shown_from);
    bool blink_on = (age % BLINK_PERIOD_MS) < BLINK_ON_MS;
    uint8_t soc = zmk_battery_state_of_charge();
    bool low = soc > 0 && soc <= LOW_BATTERY_PERCENT; /* 0 は読む前 */
    bool usb = nrf_power_usbregstatus_vbusdet_get(NRF_POWER);
    bool stable = usb && now - chg_since >= CHARGE_STABLE_MS;
    bool charging = stable && chg_low;
    bool connected = zmk_ble_active_profile_is_connected();
    const char *name;
    int color, lit;
    bool timed = false;

    if (atomic_get(&listening)) {
        name = "聞き取り中", color = lit = RED;
    } else if (atomic_get(&pairing) && age < PAIRING_MS) {
        name = "登録を消した", color = lit = WHITE, timed = true;
    } else if (!connected && age < UNCONNECTED_MS) {
        name = "つながっていない", color = WHITE, lit = blink_on ? WHITE : 0, timed = true;
    } else if (charging) {
        name = "充電中", color = lit = ORANGE;
    } else if (stable) {
        name = "充電完了", color = lit = GREEN;
    } else if (low && age < SHOW_MS) {
        name = "電池が少ない", color = ORANGE, lit = blink_on ? ORANGE : 0, timed = true;
    } else if (connected && age < SHOW_MS) {
        name = "つながっている", color = lit = GREEN, timed = true;
    } else {
        name = "消灯", color = lit = 0;
    }
    int er = 0, eg = 0, eb = 0;
    mix(lit == WHITE);
    if (lit != WHITE) {
        er = gpio_pin_set_dt(&red, (lit & RED) != 0);
        eg = gpio_pin_set_dt(&green, (lit & GREEN) != 0);
        eb = gpio_pin_set_dt(&blue, (lit & BLUE) != 0);
    }

    /* 記録は表示の種類が変わったときだけ（点滅の 1 回ごとには出さない） */
    static const char *last;
    if (name != last || er || eg || eb) {
        LOG_INF("led %s rgb=%d%d%d soc=%u connected=%d usb=%d charging=%d err=%d,%d,%d", name, (color & RED) != 0,
                (color & GREEN) != 0, (color & BLUE) != 0, soc, connected, usb, charging, er, eg, eb);
        last = name;
    }
    return timed;
}

static void tick(struct k_work *work) {
    if (atomic_get(&sleeping)) {
        return;
    }
    bool low = gpio_pin_get_dt(&chg) == 1;
    bool usb = nrf_power_usbregstatus_vbusdet_get(NRF_POWER);
    if (low != chg_low || usb != was_usb) {
        chg_since = k_uptime_get_32(); /* USB を抜き差しした直後も、充電中か完了かを数え直す */
    }
    chg_low = low;
    was_usb = usb;
    bool connected = zmk_ble_active_profile_is_connected();
    if (connected != was_connected) {
        was_connected = connected;
        atomic_set(&shown_from, k_uptime_get_32());
    }
    k_work_schedule(&tick_work, K_MSEC(show() ? TICK_MS : SLOW_TICK_MS));
}

/* 今から見せ直す */
static void restart(void) {
    atomic_set(&shown_from, k_uptime_get_32());
    if (!atomic_get(&sleeping)) {
        k_work_reschedule(&tick_work, K_NO_WAIT);
    }
}

void iroha_led_pairing(void) {
    atomic_set(&pairing, 1);
    restart();
}

void iroha_led_listening(bool on) {
    if (atomic_set(&listening, on) == on || atomic_get(&sleeping)) {
        return;
    }
    if (on) {
        show(); /* 押したらすぐ赤にする（次の tick を待たない） */
    } else {
        restart();
    }
}

static int on_event(const zmk_event_t *eh) {
    if (as_zmk_position_state_changed(eh) != NULL) {
        atomic_set(&pairing, 0);
        restart();
        return ZMK_EV_EVENT_BUBBLE;
    }
    const struct zmk_activity_state_changed *ev = as_zmk_activity_state_changed(eh);
    if (ev != NULL && ev->state == ZMK_ACTIVITY_SLEEP) {
        /* このあとすぐ電源を切る。出力の状態は切ったあとも残るので、ここで消す */
        atomic_set(&sleeping, 1);
        k_work_cancel_delayable(&tick_work);
        mix(false);
        gpio_pin_set_dt(&red, 0);
        gpio_pin_set_dt(&green, 0);
        gpio_pin_set_dt(&blue, 0);
        gpio_pin_configure_dt(&chg, GPIO_DISCONNECTED); /* 眠っている間はプルアップも外す */
    }
    return ZMK_EV_EVENT_BUBBLE;
}
ZMK_LISTENER(iroha_led, on_event);
ZMK_SUBSCRIPTION(iroha_led, zmk_activity_state_changed);
ZMK_SUBSCRIPTION(iroha_led, zmk_position_state_changed);

static int init(void) {
    int e1 = gpio_pin_configure_dt(&red, GPIO_OUTPUT_INACTIVE);
    int e2 = gpio_pin_configure_dt(&green, GPIO_OUTPUT_INACTIVE);
    int e3 = gpio_pin_configure_dt(&blue, GPIO_OUTPUT_INACTIVE);
    int ec = gpio_pin_configure_dt(&chg, GPIO_INPUT | GPIO_PULL_UP);
    int e4 = k_work_schedule(&tick_work, K_MSEC(TICK_MS));
    LOG_INF("led init %d %d %d chg %d schedule %d", e1, e2, e3, ec, e4);
    return 0;
}
SYS_INIT(init, APPLICATION, 91);
