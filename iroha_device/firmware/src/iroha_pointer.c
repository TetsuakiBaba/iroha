/*
 * 本体の向きでマウスのポインタを動かす（iroha mic だけ。2026-12-27）。
 *
 *   本体を動かす                   ポインタが動く（つながっている間はいつも）
 *   声のキーを TAP_MS 未満で離す   左クリック
 *   Enter を押したまま動かす       スクロール（ポインタは止まる）
 *   2 つのキーを同時に押して離す   ポインタを画面の中央に移し、離したときの向きを中央とする（2026-12-29）
 *
 * USB の口の側を画面に向けて、テレビのリモコンのように使う（ユーザの指定。LG のテレビのリモコンに倣う）。口の側を上げれば上、
 * 左右に振れば左右。向きの変化は XIAO の LSM6DS3TR-C のジャイロ（回る速さ）から求め、加速度センサーは「上」の向きを知るために
 * 使う。軸を本体ではなく「上」から決めるので、手首をひねって持っていても同じに動き、ひねるだけでは動かない。
 * Enter のキーを押している間だけ動かす版も作ったが、両方を試したユーザが「常に動く」を選んだ。
 *
 * 声のキーを押している間は止める（クリックの位置・話している間の動き）。押すと 0.1 秒ほど前から本体が揺れ、狙った位置からずれるので、
 * 直前の 0.2 秒の中にポインタが止まっていた時があれば、そこまで戻す（送ったのと同じ間隔で逆向きに送る）。止まっていた時が
 * 無ければ戻さない。声のキーは押した時点で録音も始まるが、いろはは 0.35 秒に満たない録音を捨てるので、文字は入らない
 * （TAP_MS はそれより短くしておく）。
 *
 * Enter のキーは、押した時点ではスクロールなのか Enter なのかが分からないので、離したときに決める（keymap では何も割り当てず、
 * ここから送る）。スクロールしていなくて ENTER_MS 未満なら Enter を送る。それより長ければ、スクロールをやめたとみなして
 * 何も送らない。縦か横かは最初に大きく動いたほうに決め、離すまで変えない。本体を上げたら「上回転」を送る。中身が上に動く
 * （ナチュラル）かどうかは Mac の設定が決める。スクロールするのは Mac の決まりで、ポインタの下のウィンドウになる。
 *
 * 動かしながら Enter を離すと、離す直前の速さで回り続け、だんだん遅くなって止まる（慣性。ユーザの要望）。止めてから離したときは
 * 続かない。いろはがつながっていれば、動きを細かいまま送り、画面のスクロールと慣性はいろはが行う（iroha_scroll.h。HID の
 * 1 目盛りずつでは、遅くなった終わりぎわに飛んで見えた）。目盛りと慣性をここで送るのは、いろはがいないとき。続いている間にどちらかのキーを押すと止まる（そのときの Enter は止めるために押したものなので、送らない）。
 *
 * ポインタを止めている間（スクロール・声）に本体が回った角度は覚えておき、離したあと、それを戻す動きではポインタを動かさない
 * （owed。2026-12-29）。戻し終わると、向きとポインタの位置の関係が押す前と同じになる。戻す向きと違う動きは、すぐにポインタを動かす。
 * 短く押しただけ（クリック・Enter）のときは覚えない（押した揺れの分だけ、次の動き出しが遅れるため）。机に置いて休んだら忘れる。
 *
 * 2 つのキーを同時に押したら、録音・クリック・Enter・スクロールはしない。画面の中央に移すのはいろはが行う（iroha_scroll.h の
 * iroha_center_send）。いろはがいなければポインタはその場のままで、離したときの向きだけを使う。
 *
 * ジャイロは止まっていても 0 にならない（部品ごとに数 dps ずれる）。値がほとんど動かない時が 0.4 秒続いたら、置いてあるとみなして
 * その値をずれとして覚え（設定の領域に保存する）、はっきり動くまでポインタを動かさない（雑音で 1 ずつ揺れた）。
 *
 * 置いたまま REST_AFTER_MS たつか、つながっていなければ、ジャイロを止めて加速度センサーだけを省電力で動かし、傾き・揺れが
 * あれば（持ち上げたら）ジャイロを動かし直す。
 *
 * 処理はすべてシステムの作業キューで行う（キーのイベントと同じ所なので、マウスの送信内容を取り合わない）。
 */
#include "iroha_scroll.h"
#include <math.h>
#include <string.h>
#include <zephyr/kernel.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/drivers/i2c.h>
#include <zephyr/dt-bindings/gpio/nordic-nrf-gpio.h>
#include <zephyr/logging/log.h>
#include <zephyr/settings/settings.h>
#include <zephyr/sys/byteorder.h>

#include <dt-bindings/zmk/hid_usage.h>
#include <dt-bindings/zmk/hid_usage_pages.h>
#include <dt-bindings/zmk/keys.h>
#include <zmk/ble.h>
#include <zmk/endpoints.h>
#include <zmk/event_manager.h>
#include <zmk/events/activity_state_changed.h>
#include <zmk/events/keycode_state_changed.h>
#include <zmk/events/position_state_changed.h>
#include <zmk/hid.h>

LOG_MODULE_REGISTER(iroha_pointer, LOG_LEVEL_INF);

#define TAP_MS 250          /* 声のキーをこれより短く押したらクリック */
#define CLICK_MS 30         /* ボタンを押したことにする時間 */
#define RESUME_MS 150       /* 声のキーを離してから動かし始めるまで（離した揺れを入れない） */

#define ENTER_POSITION 1    /* keymap の 2 番目のキー */
#define ENTER_MS 500        /* Enter のキーをこれより短く押して、スクロールしなければ Enter */
#define SCROLL_AFTER_MS 200 /* Enter のキーを押してからスクロールを始めるまで（ふつうに Enter を押した揺れを入れない） */
#define SCROLL_COUNTS 90.0f /* ポインタならこのカウント（1.5 度）動くたびに、1 目盛り回す */

/* いろはがいないときの慣性。速さは 1 秒あたりの目盛り。2026-12-27 の記録では、はじいて離したときの速さは 20〜60、止めてから離したときは 0 だった */
#define GLIDE_MIN 15.0f     /* 離したときにこれより速ければ続ける */
#define GLIDE_MAX 150.0f
#define GLIDE_STOP 4.0f     /* これより遅くなったら止める（1 目盛りずつ間が空いて見えるので） */
#define GLIDE_MS 400.0f     /* 速さが約 1/3 になるまでの時間 */
#define GLIDE_LOOK_MS 40.0f /* 離す直前の速さとして、およそこの時間をならす */
#define GLIDE_RESUME_MS 400 /* 慣性を付けて離したとき、ポインタを動かし始めるまで（はじいた手の動きを入れない） */

#define BOTH_MS 200         /* 2 つのキーの間がこれより短ければ、同時に押したとみなす */

#define SAMPLE_MS 5
#define SEND_EVERY 3        /* 15ms ごとに送る（接続の間隔と同じ） */
#define SETTLE_MS 80        /* ジャイロを動かしてから値が落ち着くまで */
#define COUNTS_PER_DEG 60.0f /* 速さ。22 では横 3008 の画面を操作しきれなかった（2026-12-27、ユーザの指摘） */
#define SLOW_DPS 3.0f       /* これより遅い動きは弱める（手の震えを抑え、細かく合わせやすくする） */
#define SMOOTH_MS 15.0f
#define STOP_DPS 0.4f       /* これより遅ければ動かさない（ずれの残りで少しずつ動き続けないように） */
#define WAKE_DPS 1.0f       /* 置いてあると分かったあとは、これより速く動くまで動かさない */

#define UNDO_MAX 12         /* 声のキーを押したときに見返す回数（約 0.2 秒） */
#define UNDO_STOPPED ((int)(COUNTS_PER_DEG / 5.5f)) /* 1 回の動きがこのカウント以下なら、止まっていたとみなす */
#define UNDO_INTERVAL_MS (SAMPLE_MS * SEND_EVERY)

#define STILL_SAMPLES 80    /* 0.4 秒 */
#define STILL_RANGE_DPS 1.0f
#define STILL_DESK_DPS 0.6f /* 揺れがこれより小さければ、手ではなく机の上などに置いてある */
#define STILL_MAX_DPS 20.0f
#define CALIBRATE_MS 3000   /* 起動した直後は、前のずれと離れた値でも受け入れる */

#define REST_AFTER_MS 5000  /* 置いたままこれだけたったら、ジャイロを止める */
#define REST_POLL_MS 100
#define REST_SETTLE_MS 300
#define REST_MOVED_G 0.04f  /* 加速度がこれだけ変わったら、持ち上げたとみなす */

/* センサーの軸で表した本体の向き（z は正面）。USB の口の側は −x（2026-12-27、持って動かした記録から決めた） */
static const float USB_SIDE[3] = {-1, 0, 0}; /* USB の口の側 */
static const float RIGHT_SIDE[3] = {0, 1, 0};  /* 正面から見て右 */

#define REG_WHO_AM_I 0x0F
#define REG_CTRL1_XL 0x10
#define REG_CTRL2_G 0x11
#define REG_CTRL3_C 0x12
#define REG_CTRL6_C 0x15
#define REG_OUTX_L_G 0x22
#define DPS_PER_LSB 0.0175f /* ±500dps */
#define G_PER_LSB 0.000122f /* ±4g */

static const struct i2c_dt_spec imu = I2C_DT_SPEC_GET(DT_NODELABEL(iroha_imu));
static const struct gpio_dt_spec imu_power = {
    .port = DEVICE_DT_GET(DT_NODELABEL(gpio1)), .pin = 8, .dt_flags = GPIO_ACTIVE_HIGH};

enum imu_mode { IMU_OFF, IMU_REST /* 加速度だけ・省電力 */, IMU_RUN };
static enum imu_mode imu_mode;
static bool ready;
static bool pointing;       /* 声・Enter のキーを押している間だけ false */
static bool voice_held, enter_held;
static int64_t enter_pressed_at;
static enum { SCROLL_NONE, SCROLL_VERTICAL, SCROLL_HORIZONTAL } scrolled; /* 今の Enter でスクロールした向き */
static bool centering;      /* 2 つのキーを同時に押した。両方を離すまで true */
static bool calibrating;
static bool resting;        /* 置いてある（look_for_stillness） */
static bool rest_known;
static int64_t running_since, resting_since;
static uint32_t last_cycles;
static float bias[3];
static float up[3];
static float rest_g[3];     /* ジャイロを止めたときの加速度 */
static bool up_known;
static float rate_x, rate_y, rest_x, rest_y;
static float owed_x, owed_y; /* ポインタを止めている間に本体が回った角度のうち、まだ戻していない分（度） */
static float kept_x, kept_y; /* キーを押す前の owed */
static bool forgetting;      /* 短く押しただけだったので、動かし始めるまでの動きは owed に足さない */
static uint8_t unsent;
static struct {
    float min[3], max[3], sum[3];
    int count;
} still;

static float dot(const float *a, const float *b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }

/* ---- ジャイロのずれの保存 ---- */

static int load_bias(const char *name, size_t len, settings_read_cb read_cb, void *arg) {
    if (!settings_name_steq(name, "gyro", NULL) || len != sizeof(bias)) {
        return -ENOENT;
    }
    return MIN(read_cb(arg, bias, sizeof(bias)), 0);
}
SETTINGS_STATIC_HANDLER_DEFINE(iroha_pointer, "iroha", NULL, load_bias, NULL, NULL);

static void set_bias(const float *value) {
    bool changed = false;
    for (int i = 0; i < 3; i++) {
        changed |= fabsf(value[i] - bias[i]) > 0.2f;
        bias[i] = value[i];
    }
    if (changed || calibrating) {
        LOG_INF("ジャイロのずれ %d %d %d mdps", (int)(bias[0] * 1000), (int)(bias[1] * 1000), (int)(bias[2] * 1000));
    }
    if (changed) { /* 書き込みの回数を減らすため、少しの違いは保存しない */
        settings_save_one("iroha/gyro", bias, sizeof(bias));
    }
}

/* ---- センサー ---- */

static void sample(struct k_work *work);
static K_WORK_DELAYABLE_DEFINE(sample_work, sample);

static void imu_set(enum imu_mode mode) {
    if (!ready || imu_mode == mode) {
        return;
    }
    /* 動かす = 208Hz（ジャイロ ±500dps・加速度 ±4g）、休む = 加速度だけ 26Hz の省電力、0 = 停止 */
    int err = i2c_reg_write_byte_dt(&imu, REG_CTRL2_G, mode == IMU_RUN ? 0x54 : 0);
    err |= i2c_reg_write_byte_dt(&imu, REG_CTRL6_C, mode == IMU_REST ? 0x10 : 0);
    err |= i2c_reg_write_byte_dt(&imu, REG_CTRL1_XL, mode == IMU_RUN ? 0x58 : mode == IMU_REST ? 0x28 : 0);
    LOG_INF("センサー %s err=%d", mode == IMU_RUN ? "動かす" : mode == IMU_REST ? "休む" : "止める", err);
    imu_mode = mode;
    if (mode == IMU_OFF) {
        k_work_cancel_delayable(&sample_work);
        return;
    }
    running_since = k_uptime_get();
    owed_x = owed_y = 0;
    up_known = rest_known = resting = false;
    still.count = 0;
    k_work_reschedule(&sample_work, K_MSEC(mode == IMU_RUN ? SETTLE_MS : REST_SETTLE_MS));
}

/* 0.4 秒のあいだ値がほとんど動かなければ、その平均をずれとする */
static void look_for_stillness(const float *raw) {
    for (int i = 0; i < 3; i++) {
        if (still.count == 0) {
            still.min[i] = still.max[i] = raw[i];
            still.sum[i] = 0;
        }
        still.min[i] = MIN(still.min[i], raw[i]);
        still.max[i] = MAX(still.max[i], raw[i]);
        still.sum[i] += raw[i];
    }
    if (++still.count < STILL_SAMPLES) {
        return;
    }
    /* ゆっくり動かし続けているのを止まっていると取り違えないように、手に持っているときは今のずれに近いときだけ */
    float mean[3], range = 0, change = 0;
    bool ok = true;
    for (int i = 0; i < 3; i++) {
        mean[i] = still.sum[i] / still.count;
        range = MAX(range, still.max[i] - still.min[i]);
        change = MAX(change, fabsf(mean[i] - bias[i]));
        ok &= fabsf(mean[i]) < STILL_MAX_DPS;
    }
    ok &= range < STILL_DESK_DPS || (range < STILL_RANGE_DPS && (calibrating || change < 1.0f));
    still.count = 0;
    if (ok) {
        set_bias(mean);
        calibrating = false;
        if (!resting) {
            LOG_INF("止まっている（揺れ %d mdps）", (int)(range * 1000));
            resting = true;
            resting_since = k_uptime_get();
        }
    }
}

/* ---- ポインタ ---- */

static struct {
    int16_t x, y;
    float turn_x, turn_y; /* そのときに本体が回った角度（度） */
} history[UNDO_MAX]; /* 送るたびの動き（動かなかった回は 0。新しいものほど後ろ。history_count 個） */
static int history_count;
static float turned_x, turned_y; /* 前に送ってから、ポインタを動かすのに使った角度（度） */

static void send_counts(int16_t x, int16_t y) {
    zmk_hid_mouse_movement_set(x, y);
    zmk_endpoint_send_mouse_report();
    zmk_hid_mouse_movement_set(0, 0);
}

static void undo_step(struct k_work *work) {
    if (history_count > 0) {
        history_count--;
        send_counts(-history[history_count].x, -history[history_count].y);
        k_work_reschedule(k_work_delayable_from_work(work), K_MSEC(UNDO_INTERVAL_MS));
    }
}
static K_WORK_DELAYABLE_DEFINE(undo_work, undo_step);

/* 声のキーを押したときに呼ぶ。見返す範囲でいちばん遅かった時（同じなら新しいほう）まで、新しいものから順に戻す */
static void undo_press_motion(void) {
    int slowest = -1, best = UNDO_STOPPED * UNDO_STOPPED, x = 0, y = 0;
    for (int i = 0; i < history_count; i++) {
        int speed = history[i].x * history[i].x + history[i].y * history[i].y;
        if (speed <= best) {
            best = speed;
            slowest = i;
        }
    }
    int keep = slowest < 0 ? history_count : slowest + 1;
    history_count -= keep;
    memmove(history, history + keep, history_count * sizeof(history[0]));
    for (int i = 0; i < history_count; i++) {
        x += history[i].x;
        y += history[i].y;
        /* ポインタだけを戻すので、その分の角度は戻していないことになる */
        owed_x += history[i].turn_x;
        owed_y += history[i].turn_y;
    }
    LOG_INF("押すときの動き %d/%d を戻す（%d 回）", x, y, history_count);
    k_work_reschedule(&undo_work, K_NO_WAIT);
}

static void send_motion(void) {
    int x = CLAMP((int)rest_x, -2000, 2000), y = CLAMP((int)rest_y, -2000, 2000);
    rest_x -= x;
    rest_y -= y;
    if (x || y) {
        send_counts(x, y);
    }
    if (history_count == UNDO_MAX) {
        history_count--;
        memmove(history, history + 1, history_count * sizeof(history[0]));
    }
    history[history_count].x = x;
    history[history_count].y = y;
    history[history_count].turn_x = turned_x;
    history[history_count++].turn_y = turned_y;
    turned_x = turned_y = 0;
}

/* 本体が step 度回ったうち、ポインタを動かしてよい割合。owed を戻す向きの動きは、戻し終わるまで 0 */
static float pay_back(float *owed, float step) {
    if (*owed * step >= 0) {
        return 1;
    }
    float paid = MIN(fabsf(*owed), fabsf(step));
    *owed += step > 0 ? paid : -paid;
    return 1 - paid / fabsf(step);
}

static void send_wheel(int x, int y) {
    zmk_hid_mouse_scroll_set(x, -y); /* 目盛りは上が正 */
    zmk_endpoint_send_mouse_report();
    zmk_hid_mouse_scroll_set(0, 0);
}

static float flick_x, flick_y; /* 近ごろの速さ（dps） */
static float glide_speed, glide_rest;
static bool smooth;            /* 今のスクロールは、いろはに出してもらう */

static void glide_step(struct k_work *work) {
    const float dt = SAMPLE_MS * SEND_EVERY;
    glide_rest += glide_speed * dt / 1000;
    glide_speed *= expf(-dt / GLIDE_MS);
    int n = (int)glide_rest;
    glide_rest -= n;
    if (n) {
        send_wheel(scrolled == SCROLL_HORIZONTAL ? n : 0, scrolled == SCROLL_VERTICAL ? n : 0);
    }
    if (fabsf(glide_speed) > GLIDE_STOP && zmk_ble_active_profile_is_connected()) {
        k_work_reschedule(k_work_delayable_from_work(work), K_MSEC(SAMPLE_MS * SEND_EVERY));
    }
}
static K_WORK_DELAYABLE_DEFINE(glide_work, glide_step);

/* スクロールしたあと Enter を離したときに呼ぶ */
static bool start_glide(void) {
    float dps = voice_held ? 0 : scrolled == SCROLL_HORIZONTAL ? flick_x : flick_y;
    float speed = dps * COUNTS_PER_DEG / SCROLL_COUNTS;
    bool glide = scrolled != SCROLL_NONE && fabsf(speed) >= GLIDE_MIN;
    if (scrolled != SCROLL_NONE) {
        LOG_INF("離したときの速さ %d 目盛り/秒%s", (int)speed, glide ? "（続ける）" : "");
    }
    if (scrolled != SCROLL_NONE && smooth) {
        iroha_scroll_send(SCROLL_END, scrolled == SCROLL_HORIZONTAL, 0, CLAMP(dps * 10, -32000, 32000));
    } else if (glide) {
        glide_speed = CLAMP(speed, -GLIDE_MAX, GLIDE_MAX);
        glide_rest = 0;
        k_work_reschedule(&glide_work, K_NO_WAIT);
    }
    return glide;
}

static void send_scroll(void) {
    if (!enter_held || voice_held || k_uptime_get() - enter_pressed_at < SCROLL_AFTER_MS) {
        rest_x = rest_y = 0;
        return;
    }
    if (scrolled == SCROLL_NONE && MAX(fabsf(rest_x), fabsf(rest_y)) >= SCROLL_COUNTS) {
        scrolled = fabsf(rest_x) > fabsf(rest_y) ? SCROLL_HORIZONTAL : SCROLL_VERTICAL;
        smooth = iroha_scroll_host() != SCROLL_HOST_NONE;
        LOG_INF("スクロール %s%s", scrolled == SCROLL_HORIZONTAL ? "横" : "縦", smooth ? "（いろは）" : "");
        if (smooth) {
            rest_x = rest_y = 0; /* ここまでの動きは、始めるかどうかを決めるために使った。足すと最初に飛ぶ */
            iroha_scroll_send(SCROLL_BEGIN, scrolled == SCROLL_HORIZONTAL, 0, 0);
            return;
        }
    }
    if (scrolled == SCROLL_NONE) {
        return;
    }
    if (smooth) {
        bool horizontal = scrolled == SCROLL_HORIZONTAL;
        int d = CLAMP((int)(horizontal ? rest_x : rest_y), -32000, 32000);
        iroha_scroll_send(SCROLL_MOVE, horizontal, d, CLAMP((horizontal ? flick_x : flick_y) * 10, -32000, 32000));
        rest_x = horizontal ? rest_x - d : 0;
        rest_y = horizontal ? 0 : rest_y - d;
        return;
    }
    int x = scrolled == SCROLL_HORIZONTAL ? (int)(rest_x / SCROLL_COUNTS) : 0;
    int y = scrolled == SCROLL_VERTICAL ? (int)(rest_y / SCROLL_COUNTS) : 0;
    rest_x = scrolled == SCROLL_HORIZONTAL ? rest_x - x * SCROLL_COUNTS : 0;
    rest_y = scrolled == SCROLL_VERTICAL ? rest_y - y * SCROLL_COUNTS : 0;
    if (x || y) {
        send_wheel(x, y);
    }
}

static void move(const float *w, const float *a, float dt) {
    float norm = sqrtf(dot(a, a));
    if (!up_known) {
        if (norm < 0.5f) {
            return;
        }
        for (int i = 0; i < 3; i++) {
            up[i] = a[i] / norm;
        }
        up_known = true;
        rate_x = rate_y = rest_x = rest_y = flick_x = flick_y = 0;
    }
    /* 「上」を回転に合わせて動かし、加速度の向きへ少しずつ寄せる（強く振っている間は寄せない） */
    float k = dt * 0.0174533f;
    float moved[3] = {up[0] - (w[1] * up[2] - w[2] * up[1]) * k, up[1] - (w[2] * up[0] - w[0] * up[2]) * k,
                      up[2] - (w[0] * up[1] - w[1] * up[0]) * k};
    float pull = norm > 0.8f && norm < 1.2f ? 0.02f : 0;
    for (int i = 0; i < 3; i++) {
        up[i] = moved[i] + pull * (a[i] / norm - moved[i]);
    }
    norm = sqrtf(dot(up, up));
    for (int i = 0; i < 3; i++) {
        up[i] /= norm;
    }

    /* 上下の軸 = USB の口の向き × 上（水平で、USB の口の向きと直角）。左右の軸 = その軸 × USB の口の向き。どちらも USB の口の
     * 向きと直角なので、ひねり（USB の口の向きを軸にした回転）は入らない。USB の口がほぼ真上・真下を向いていて決められない
     * ときは、本体の横の軸と「上」を使う */
    float tilt[3] = {USB_SIDE[1] * up[2] - USB_SIDE[2] * up[1], USB_SIDE[2] * up[0] - USB_SIDE[0] * up[2],
                     USB_SIDE[0] * up[1] - USB_SIDE[1] * up[0]};
    norm = sqrtf(dot(tilt, tilt));
    float pitch, yaw;
    if (norm > 0.3f) {
        for (int i = 0; i < 3; i++) {
            tilt[i] /= norm;
        }
        float turn[3] = {tilt[1] * USB_SIDE[2] - tilt[2] * USB_SIDE[1], tilt[2] * USB_SIDE[0] - tilt[0] * USB_SIDE[2],
                         tilt[0] * USB_SIDE[1] - tilt[1] * USB_SIDE[0]};
        pitch = dot(w, tilt);
        yaw = dot(w, turn);
    } else {
        pitch = dot(w, RIGHT_SIDE);
        yaw = dot(w, up);
    }

    float blend = dt * 1000 / (SMOOTH_MS + dt * 1000);
    rate_x += blend * (-yaw - rate_x);
    rate_y += blend * (-pitch - rate_y);
    blend = dt * 1000 / (GLIDE_LOOK_MS + dt * 1000);
    flick_x += blend * (rate_x - flick_x);
    flick_y += blend * (rate_y - flick_y);
    float speed = sqrtf(rate_x * rate_x + rate_y * rate_y);
    if (speed > WAKE_DPS) {
        resting = false;
    }
    if (!resting && speed >= STOP_DPS) {
        float gain = COUNTS_PER_DEG * dt * speed / (speed + SLOW_DPS);
        float turn_x = rate_x * dt, turn_y = rate_y * dt, free_x = 1, free_y = 1;
        if (pointing) {
            free_x = pay_back(&owed_x, turn_x);
            free_y = pay_back(&owed_y, turn_y);
            turned_x += turn_x * free_x;
            turned_y += turn_y * free_y;
        } else if (!forgetting) {
            owed_x += turn_x;
            owed_y += turn_y;
        }
        rest_x += rate_x * gain * free_x;
        rest_y += rate_y * gain * free_y;
    }
    if (++unsent >= SEND_EVERY) {
        unsent = 0;
        if (pointing) {
            send_motion();
        } else {
            send_scroll();
        }
    }
}

/* 休んでいる間: 加速度が変わったら（持ち上げたら）ジャイロを動かす */
static void look_for_lift(const float *a) {
    if (!rest_known) {
        memcpy(rest_g, a, sizeof(rest_g));
        rest_known = true;
    }
    for (int i = 0; i < 3; i++) {
        if (fabsf(a[i] - rest_g[i]) > REST_MOVED_G && zmk_ble_active_profile_is_connected()) {
            imu_set(IMU_RUN);
            return;
        }
    }
    k_work_reschedule(&sample_work, K_MSEC(REST_POLL_MS));
}

static void sample(struct k_work *work) {
    uint8_t reg = REG_OUTX_L_G, b[12];
    uint32_t cycles = k_cycle_get_32();
    float dt = k_cyc_to_us_floor32(cycles - last_cycles) / 1e6f;
    last_cycles = cycles;
    dt = dt > 0.05f ? SAMPLE_MS / 1000.0f : dt; /* 動かし始めた最初の回 */
    int err = i2c_write_read_dt(&imu, &reg, 1, b, sizeof(b));
    if (err) {
        LOG_ERR("センサーの読み取り %d", err);
        k_work_reschedule(&sample_work, K_SECONDS(1));
        return;
    }
    float raw[3], w[3], a[3];
    for (int i = 0; i < 3; i++) {
        raw[i] = (int16_t)sys_get_le16(b + 2 * i) * DPS_PER_LSB;
        w[i] = raw[i] - bias[i];
        a[i] = (int16_t)sys_get_le16(b + 6 + 2 * i) * G_PER_LSB;
    }
    if (imu_mode == IMU_REST) {
        look_for_lift(a);
        return;
    }
#if IS_ENABLED(CONFIG_IROHA_POINTER_LOG)
    static uint8_t n;
    if (++n % 20 == 0) {
        LOG_INF("w %d %d %d dps a %d %d %d mg", (int)w[0], (int)w[1], (int)w[2], (int)(a[0] * 1000),
                (int)(a[1] * 1000), (int)(a[2] * 1000));
    }
#endif
    int64_t now = k_uptime_get();
    move(w, a, dt); /* ポインタを止めている間も、回った角度を数える */
    look_for_stillness(raw);
    if (calibrating && now - running_since > CALIBRATE_MS) {
        calibrating = false;
    }
    if (!calibrating && pointing &&
        ((resting && now - resting_since > REST_AFTER_MS) || !zmk_ble_active_profile_is_connected())) {
        imu_set(IMU_REST);
        return;
    }
    k_work_reschedule(&sample_work, K_MSEC(SAMPLE_MS));
}

/* ---- クリック ---- */

static void release_button(struct k_work *work) {
    zmk_hid_mouse_button_release(0);
    zmk_endpoint_send_mouse_report();
}
static K_WORK_DELAYABLE_DEFINE(release_button_work, release_button);

static void click(void) {
    LOG_INF("クリック");
    /* 押したときの取り消しの途中なら、残りを先に終える */
    k_work_cancel_delayable(&undo_work);
    while (history_count > 0) {
        history_count--;
        send_counts(-history[history_count].x, -history[history_count].y);
    }
    zmk_hid_mouse_movement_set(0, 0);
    zmk_hid_mouse_button_press(0);
    zmk_endpoint_send_mouse_report();
    k_work_reschedule(&release_button_work, K_MSEC(CLICK_MS));
}

/* ---- イベント ---- */

static void resume(struct k_work *work) {
    if (voice_held || enter_held) {
        return;
    }
    history_count = 0;
    rest_x = rest_y = turned_x = turned_y = 0;
    LOG_INF("戻す分 %d/%d（0.1 度）", (int)(owed_x * 10), (int)(owed_y * 10));
    pointing = true;
    imu_set(IMU_RUN);
}
static K_WORK_DELAYABLE_DEFINE(resume_work, resume);

static void hold_pointer(void) {
    k_work_cancel_delayable(&glide_work);
    if (iroha_scroll_host() == SCROLL_HOST_GLIDING) {
        iroha_scroll_send(SCROLL_BRAKE, false, 0, 0);
    }
    k_work_cancel_delayable(&resume_work);
    kept_x = owed_x;
    kept_y = owed_y;
    forgetting = false;
    if (pointing) {
        pointing = false;
        undo_press_motion();
    }
}

/* 短く押しただけのとき */
static void forget_press_motion(void) {
    owed_x = kept_x;
    owed_y = kept_y;
    forgetting = true;
}

/* ---- 2 つのキーを同時に押す ---- */

static void start_centering(void) {
    LOG_INF("中央に合わせる");
    centering = true;
    if (scrolled != SCROLL_NONE && smooth) {
        iroha_scroll_send(SCROLL_END, scrolled == SCROLL_HORIZONTAL, 0, 0);
    }
    scrolled = SCROLL_NONE;
    k_work_cancel_delayable(&undo_work); /* 中央に移したあとで動かさない */
    history_count = 0;
    iroha_center_send(true);
}

/* どちらかのキーを離すたびに呼ぶ。両方を離したときの向きを中央とする */
static void centering_released(void) {
    if (voice_held || enter_held) {
        return;
    }
    centering = false;
    owed_x = owed_y = 0;
    iroha_center_send(false);
    k_work_reschedule(&resume_work, K_MSEC(RESUME_MS));
}

static void release_enter(struct k_work *work) {
    raise_zmk_keycode_state_changed_from_encoded(ENTER, false, k_uptime_get());
}
static K_WORK_DELAYABLE_DEFINE(release_enter_work, release_enter);

static int64_t voice_pressed_at;

static void enter_changed(bool pressed) {
    static bool brake; /* 慣性を止めるために押した */
    enter_held = pressed;
    if (pressed) {
        enter_pressed_at = k_uptime_get();
        scrolled = SCROLL_NONE;
        brake = k_work_delayable_is_pending(&glide_work) || iroha_scroll_host() == SCROLL_HOST_GLIDING;
        hold_pointer();
        rest_x = rest_y = 0;
        if (voice_held && enter_pressed_at - voice_pressed_at < BOTH_MS) {
            start_centering();
        }
        return;
    }
    if (centering) {
        centering_released();
        return;
    }
    if (scrolled == SCROLL_NONE && !voice_held) {
        forget_press_motion();
    }
    if (scrolled == SCROLL_NONE && !brake && k_uptime_get() - enter_pressed_at < ENTER_MS) {
        if (k_work_delayable_is_pending(&release_enter_work)) {
            release_enter(NULL); /* 続けて押したとき */
        }
        raise_zmk_keycode_state_changed_from_encoded(ENTER, true, k_uptime_get());
        k_work_reschedule(&release_enter_work, K_MSEC(CLICK_MS));
    }
    bool glide = start_glide();
    k_work_reschedule(&resume_work, K_MSEC(glide ? GLIDE_RESUME_MS : RESUME_MS));
}

static int on_event(const zmk_event_t *eh) {
    const struct zmk_keycode_state_changed *key = as_zmk_keycode_state_changed(eh);
    if (key && key->usage_page == HID_USAGE_KEY && key->keycode == HID_USAGE_KEY_KEYBOARD_F13) {
        voice_held = key->state;
        if (key->state) {
            voice_pressed_at = k_uptime_get();
            hold_pointer();
            if (enter_held && voice_pressed_at - enter_pressed_at < BOTH_MS) {
                start_centering();
            }
        } else if (centering) {
            centering_released();
        } else {
            if (k_uptime_get() - voice_pressed_at < TAP_MS) {
                click();
                if (!enter_held) {
                    forget_press_motion();
                }
            }
            k_work_reschedule(&resume_work, K_MSEC(RESUME_MS));
        }
    }
    const struct zmk_position_state_changed *position = as_zmk_position_state_changed(eh);
    if (position && position->position == ENTER_POSITION) {
        enter_changed(position->state);
    }
    const struct zmk_activity_state_changed *activity = as_zmk_activity_state_changed(eh);
    if (activity && activity->state == ZMK_ACTIVITY_SLEEP) {
        /* 出力の状態は電源を切ったあとも残るので、センサーの電源もここで切る */
        k_work_cancel_delayable(&resume_work);
        imu_set(IMU_OFF);
        ready = false;
        gpio_pin_set_dt(&imu_power, 0);
    }
    return ZMK_EV_EVENT_BUBBLE;
}
ZMK_LISTENER(iroha_pointer, on_event);
ZMK_SUBSCRIPTION(iroha_pointer, zmk_keycode_state_changed);
ZMK_SUBSCRIPTION(iroha_pointer, zmk_position_state_changed);
ZMK_SUBSCRIPTION(iroha_pointer, zmk_activity_state_changed);

static void setup(struct k_work *work) {
    uint8_t id = 0;
    int err = i2c_reg_read_byte_dt(&imu, REG_WHO_AM_I, &id);
    err = err ? err : i2c_reg_write_byte_dt(&imu, REG_CTRL3_C, 0x44); /* 読み取り中に値を更新しない・番地を自動で進める */
    LOG_INF("センサー id=0x%02x err=%d", id, err);
    if (err || id != 0x6A) {
        return;
    }
    ready = calibrating = pointing = true;
    imu_set(IMU_RUN);
}
static K_WORK_DELAYABLE_DEFINE(setup_work, setup);

static int init(void) {
    gpio_pin_configure_dt(&imu_power, GPIO_OUTPUT_ACTIVE | NRF_GPIO_DRIVE_S0H1);
    k_work_schedule(&setup_work, K_MSEC(1000)); /* 保存した値（settings）を読み終えてから */
    return 0;
}
SYS_INIT(init, APPLICATION, 93);
