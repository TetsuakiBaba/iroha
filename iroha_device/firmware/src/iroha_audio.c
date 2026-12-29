/*
 * いろは専用キーボードの検証用の GATT サービス。
 *
 * サービス 75da91a4-213d-4781-9f0f-cc533e64952b
 *   …952c 音声（notify）  1 通知 = 20ms。先頭 12 バイト + IMA ADPCM 160 バイト
 *   …952d 操作（write）   先頭 1 バイトが命令（下の enum op）
 *   …952e 状態（read）    struct status（調べるため。受け側の動きには使わない）
 *   …952f 機器（read）    struct device_info（iroha mic か iroha key か。2026-12-18）
 *
 * iroha mic と iroha key は同じファームウェアで、違うのはビルドの設定（CONFIG_IROHA_MIC / CONFIG_IROHA_KEY）が決める
 * 機器の名前と device_info.kind だけ。通知・命令の並びは同じ。
 *
 * どれも暗号化した接続（ペアリング済み）でしか使えない。集音中は赤の LED を点ける（iroha_led.c）。
 *
 * 音声は PDM の割り込み → 符号化のスレッド → 待ち行列 → 送信のスレッドの順に流す。送信待ちは
 * CONFIG_IROHA_PROBE_IN_FLIGHT 個までにして、残りは自分の待ち行列に置く（キー入力の通知が音声の後ろに長く並ばないように）。
 */
#include <string.h>
#include "iroha_led.h"
#include "iroha_scroll.h"
#include <zephyr/kernel.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/bluetooth/uuid.h>
#include <zephyr/drivers/clock_control/nrf_clock_control.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/irq.h>
#include <zephyr/random/random.h>
#include <zephyr/retention/bootmode.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/sys/reboot.h>
#include <zephyr/logging/log.h>
#include <nrfx_pdm.h>
#include <hal/nrf_gpio.h>
#include <zephyr/dt-bindings/gpio/nordic-nrf-gpio.h>

#include <zmk/event_manager.h>
#include <zmk/events/keycode_state_changed.h>
#include <dt-bindings/zmk/hid_usage.h>
#include <dt-bindings/zmk/hid_usage_pages.h>

LOG_MODULE_REGISTER(iroha_audio, LOG_LEVEL_INF);

#define UUID_BASE(last) BT_UUID_128_ENCODE(0x75da91a4, 0x213d, 0x4781, 0x9f0f, 0xcc533e649500ULL + (last))
#define UUID_SERVICE BT_UUID_DECLARE_128(UUID_BASE(0x2b))
#define UUID_AUDIO BT_UUID_DECLARE_128(UUID_BASE(0x2c))
#define UUID_CONTROL BT_UUID_DECLARE_128(UUID_BASE(0x2d))
#define UUID_STATUS BT_UUID_DECLARE_128(UUID_BASE(0x2e))
#define UUID_DEVICE BT_UUID_DECLARE_128(UUID_BASE(0x2f))

#define RATE 16000
#define BLOCK 320 /* 20ms */
#define BLOCKS 8
#define PAYLOAD (BLOCK / 2)

enum op {
    OP_STOP = 0,
    OP_START_MIC = 1,       /* マイクの音声 */
    OP_START_PATTERN = 2,   /* 決まった並びのデータ（量と欠けを測る） */
    OP_GAIN = 3,            /* + u8: 0〜80（0.5dB 刻み、40 = 0dB） */
    OP_CONN_PARAM = 4,      /* + u16 最小間隔 u16 最大間隔（1.25ms 単位） u16 latency */
    OP_KEY = 5,             /* + u32: (usage page << 16 | usage id)。1 回押して離す */
    OP_BOOTLOADER = 6,      /* 書き込みの状態にする */
    OP_KEYS = 7,            /* + u32 キー（OP_KEY と同じ） u8 回数（40 まで） u8 間隔（10ms 単位）。押した時刻を音声の通知で返す */
    OP_HOLD = 8,            /* + u32 キー u16 ミリ秒。その間だけ押したままにする */
    OP_SCROLL = 9,          /* + u8 enum iroha_scroll_host。受け側がスクロールを出せるか（2026-12-27、protocol 2） */
};

/* このキーを押している間だけ録音する。受け側が音声の通知を受けていないときは録音しない */
#define VOICE_PAGE HID_USAGE_KEY
#define VOICE_KEY HID_USAGE_KEY_KEYBOARD_F13

enum { FLAG_PATTERN = 1, FLAG_END = 2, FLAG_KEYS = 4 /* data = 押した時刻 u32 × seq 個 */,
       FLAG_SCROLL = 8 /* 見出しだけ。enqueue の下の iroha_scroll_send */,
       FLAG_CENTER = 16 /* 見出しだけ。index = 押したら 1、離したら 0。iroha_center_send（2026-12-29） */ };

struct packet {
    uint8_t flags;
    uint8_t utterance;
    uint16_t seq;
    int16_t predictor;
    uint8_t index;
    uint8_t queued;      /* 送る時点で後ろに並んでいた数 */
    uint32_t uptime_ms;  /* この 20ms を録り終えた時刻 */
    uint8_t data[PAYLOAD];
} __packed;

struct status {
    uint8_t version;
    uint8_t gain;
    uint16_t interval;   /* 1.25ms 単位 */
    uint16_t latency;
    uint16_t mtu;
    uint8_t tx_phy;
    uint8_t rx_phy;
    uint16_t tx_len;
    uint32_t dropped;    /* 待ち行列があふれて捨てた数 */
    uint32_t send_errors;
    uint32_t pdm_errors;
    uint16_t max_queued;
    uint16_t first_block_ms; /* 開始の命令から最初の 20ms を録り終えるまで */
    uint32_t key_uptime_ms;  /* 最後に押したキーの時刻 */
} __packed;

/* 機器の種類。受け側（いろは）はこれで iroha mic か iroha key かを見分ける。並びを変えたら format を進める */
enum { KIND_MIC = 1, KIND_KEY = 2 };
struct device_info {
    uint8_t format;     /* 1 */
    uint8_t kind;
    uint16_t protocol;  /* 音声の通知・命令の並びの版。2 = OP_SCROLL がある */
} __packed;

static const struct device_info device_info = {
    .format = 1,
    .kind = IS_ENABLED(CONFIG_IROHA_KEY) ? KIND_KEY : KIND_MIC,
    .protocol = 2,
};

static const struct gpio_dt_spec mic_power = {
    .port = DEVICE_DT_GET(DT_NODELABEL(gpio1)), .pin = 10, .dt_flags = GPIO_ACTIVE_HIGH};

K_MSGQ_DEFINE(blocks, sizeof(int16_t *), BLOCKS, 4);
K_MSGQ_DEFINE(packets, sizeof(struct packet), CONFIG_IROHA_PROBE_QUEUE, 4);
static K_SEM_DEFINE(in_flight, CONFIG_IROHA_PROBE_IN_FLIGHT, CONFIG_IROHA_PROBE_IN_FLIGHT);

static nrfx_pdm_t pdm = NRFX_PDM_INSTANCE(0);
static int16_t buffers[BLOCKS][BLOCK];
static uint8_t next_buffer;
static struct onoff_client clock_client;

static struct bt_conn *target;
static atomic_t mode; /* 0 = 止まっている、OP_START_MIC / OP_START_PATTERN */
static atomic_t finishing;
static uint8_t utterance;
static uint16_t seq;
static int16_t predictor;
static int8_t step_index;
static uint8_t gain = 60; /* +10dB */
static int64_t started_at;
static bool first_block;      /* 録り始めの 1 個目は、録り終わる前に渡ってくる（実測 0〜1ms）ので捨てる */
static float hp_x, hp_y;      /* 低い成分を除くフィルタの状態 */
static struct status st = {.version = 1};

/* ---- IMA ADPCM ---- */

static const int16_t steps[89] = {
    7,     8,     9,     10,    11,    12,    13,    14,    16,    17,    19,    21,    23,
    25,    28,    31,    34,    37,    41,    45,    50,    55,    60,    66,    73,    80,
    88,    97,    107,   118,   130,   143,   157,   173,   190,   209,   230,   253,   279,
    307,   337,   371,   408,   449,   494,   544,   598,   658,   724,   796,   876,   963,
    1060,  1166,  1282,  1411,  1552,  1707,  1878,  2066,  2272,  2499,  2749,  3024,  3327,
    3660,  4026,  4428,  4871,  5358,  5894,  6484,  7132,  7845,  8630,  9493,  10442, 11487,
    12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767};
static const int8_t index_table[8] = {-1, -1, -1, -1, 2, 4, 6, 8};

static uint8_t encode(int16_t sample) {
    int32_t step = steps[step_index], diff = sample - predictor, delta = step >> 3;
    uint8_t code = 0;
    if (diff < 0) {
        code = 8;
        diff = -diff;
    }
    for (uint8_t bit = 4; bit; bit >>= 1) {
        if (diff >= step) {
            code |= bit;
            diff -= step;
            delta += step;
        }
        step >>= 1;
    }
    predictor = CLAMP(predictor + (code & 8 ? -delta : delta), INT16_MIN, INT16_MAX);
    step_index = CLAMP(step_index + index_table[code & 7], 0, 88);
    return code;
}

/* ---- 送信 ---- */

static void sent(struct bt_conn *conn, void *user_data) { k_sem_give(&in_flight); }

extern const struct bt_gatt_service_static iroha_service;

static void sender(void) {
    static struct packet p;
    for (;;) {
        k_msgq_get(&packets, &p, K_FOREVER);
        /* 切断で完了の知らせが来なくても止まり続けないように、待つのは 2 秒まで */
        bool slot = k_sem_take(&in_flight, K_SECONDS(2)) == 0;
        if (!target) {
            if (slot) {
                k_sem_give(&in_flight);
            }
            continue;
        }
        p.queued = k_msgq_num_used_get(&packets);
        struct bt_gatt_notify_params params = {
            .attr = &iroha_service.attrs[2],
            .data = &p,
            .len = p.flags & (FLAG_END | FLAG_SCROLL | FLAG_CENTER) ? offsetof(struct packet, data) : sizeof(p),
            .func = sent,
        };
        if (bt_gatt_notify_cb(target, &params) < 0) {
            st.send_errors++;
            if (slot) {
                k_sem_give(&in_flight);
            }
        }
    }
}
K_THREAD_DEFINE(iroha_sender, 2048, sender, NULL, NULL, NULL, 8, 0, 0);

static void enqueue(const struct packet *p) {
    if (k_msgq_put(&packets, p, K_NO_WAIT) < 0) {
        st.dropped++;
    }
    st.max_queued = MAX(st.max_queued, k_msgq_num_used_get(&packets));
}

static void enqueue_end(uint8_t flags) {
    struct packet p = {.flags = flags | FLAG_END, .utterance = utterance, .seq = seq,
                       .uptime_ms = k_uptime_get_32()};
    k_msgq_put(&packets, &p, K_MSEC(500));
}

/* ---- スクロール（iroha_scroll.h） ---- */

static atomic_t scroll_host;

enum iroha_scroll_host iroha_scroll_host(void) {
    return target && bt_gatt_is_subscribed(target, &iroha_service.attrs[2], BT_GATT_CCC_NOTIFY)
               ? atomic_get(&scroll_host) : SCROLL_HOST_NONE;
}

/* 見出しの使い方: utterance = スクロールの番号、seq = その中の番号、predictor = delta、index = phase、
 * uptime_ms の下位 16 ビット = speed、上位 16 ビット = 横なら 1 */
void iroha_scroll_send(enum iroha_scroll_phase phase, bool horizontal, int16_t delta, int16_t speed) {
    static struct packet p = {.flags = FLAG_SCROLL};
    if (phase == SCROLL_BEGIN) {
        p.utterance++;
        p.seq = 0;
    } else {
        p.seq++;
    }
    p.predictor = delta;
    p.index = phase;
    p.uptime_ms = (uint16_t)speed | (uint32_t)horizontal << 16;
    enqueue(&p);
}

/* ---- マイク ---- */

static void pdm_handler(nrfx_pdm_evt_t const *evt) {
    if (evt->error != NRFX_PDM_NO_ERROR) {
        st.pdm_errors++;
    }
    if (evt->buffer_released && atomic_get(&mode) == OP_START_MIC) {
        int16_t *b = evt->buffer_released;
        if (k_msgq_put(&blocks, &b, K_NO_WAIT) < 0) {
            st.pdm_errors++;
        }
    }
    if (evt->buffer_requested) {
        if (nrfx_pdm_buffer_set(&pdm, buffers[next_buffer], BLOCK) != NRFX_SUCCESS) {
            st.pdm_errors++;
        }
        next_buffer = (next_buffer + 1) % BLOCKS;
    }
}

static void encoder(void) {
    static struct packet p;
    int16_t *b;
    for (;;) {
        k_msgq_get(&blocks, &b, K_FOREVER);
        if (atomic_get(&mode) != OP_START_MIC) {
            continue;
        }
        if (first_block) {
            first_block = false;
            hp_x = b[BLOCK - 1];
            continue;
        }
        /* 1 次の高域通過（約 80Hz）。マイクの電源を入れた直後の大きな揺れと直流を除く */
        for (int i = 0; i < BLOCK; i++) {
            hp_y = b[i] - hp_x + 0.97f * hp_y;
            hp_x = b[i];
            /* 最初の 60ms は無音にする（電源を入れた直後の揺れが残り、無音でも「は。」と認識された） */
            b[i] = seq < 3 ? 0 : CLAMP(hp_y, INT16_MIN, INT16_MAX);
        }
        if (seq == 0) {
            st.first_block_ms = k_uptime_get() - started_at;
        }
        p.flags = 0;
        p.utterance = utterance;
        p.seq = seq++;
        p.predictor = predictor;
        p.index = step_index;
        p.uptime_ms = k_uptime_get_32();
        for (int i = 0; i < PAYLOAD; i++) {
            uint8_t lo = encode(b[2 * i]);
            p.data[i] = lo | encode(b[2 * i + 1]) << 4;
        }
        enqueue(&p);
        if (atomic_cas(&finishing, 1, 0)) {
            /* 離したあとの最後の 20ms まで送ってから終わりの印を付ける */
            atomic_set(&mode, 0);
            nrfx_pdm_stop(&pdm);
            enqueue_end(0);
        }
    }
}
K_THREAD_DEFINE(iroha_encoder, 1536, encoder, NULL, NULL, NULL, 6, K_FP_REGS, 0);

static void pattern_tick(struct k_timer *t);
static K_TIMER_DEFINE(pattern_timer, pattern_tick, NULL);

static void pattern_tick(struct k_timer *t) {
    static struct packet p;
    p.flags = FLAG_PATTERN;
    p.utterance = utterance;
    p.seq = seq++;
    p.uptime_ms = k_uptime_get_32();
    for (int i = 0; i < PAYLOAD; i++) {
        p.data[i] = p.seq * 31 + i;
    }
    enqueue(&p);
}

static void hfclk(bool on) {
    struct onoff_manager *mgr = z_nrf_clock_control_get_onoff(CLOCK_CONTROL_NRF_SUBSYS_HF);
    if (on) {
        sys_notify_init_spinwait(&clock_client.notify);
        onoff_request(mgr, &clock_client);
    } else {
        onoff_release(mgr);
    }
}

/* ---- 操作（システムの作業キューで行う） ---- */

struct command {
    uint8_t op;
    uint8_t arg[6];
};
K_MSGQ_DEFINE(commands, sizeof(struct command), 8, 4);

static void finish(void) {
    int m = atomic_get(&mode);
    if (m == OP_START_MIC) {
        atomic_set(&finishing, 1);
        /* 符号化のスレッドが次の 20ms を受けて止める。届かなければここで止める */
        for (int i = 0; i < 10 && atomic_get(&mode); i++) {
            k_msleep(10);
        }
        if (atomic_set(&mode, 0)) {
            nrfx_pdm_stop(&pdm);
            atomic_set(&finishing, 0);
            enqueue_end(0);
        }
        k_msleep(5);
        gpio_pin_set_dt(&mic_power, 0);
        hfclk(false);
    } else if (m == OP_START_PATTERN) {
        k_timer_stop(&pattern_timer);
        atomic_set(&mode, 0);
        enqueue_end(FLAG_PATTERN);
    }
    iroha_led_listening(false);
}

static void start(uint8_t op) {
    finish();
    started_at = k_uptime_get();
    utterance++;
    seq = 0;
    predictor = 0;
    step_index = 0;
    first_block = true;
    hp_x = hp_y = 0;
    st.dropped = st.send_errors = st.pdm_errors = 0;
    st.max_queued = st.first_block_ms = 0;
    k_msgq_purge(&blocks);
    atomic_set(&mode, op);
    iroha_led_listening(true);
    if (op == OP_START_PATTERN) {
        k_timer_start(&pattern_timer, K_MSEC(20), K_MSEC(20));
        return;
    }
    gpio_pin_set_dt(&mic_power, 1);
    hfclk(true);
    nrf_pdm_gain_set(pdm.p_reg, gain, gain);
    nrfx_err_t err = nrfx_pdm_start(&pdm);
    if (err != NRFX_SUCCESS) {
        LOG_ERR("pdm start 0x%08x", err);
        st.pdm_errors++;
    }
}

/* 録音の開始と停止は専用の作業キューで行う。止めるときに最後の 20ms を待つので、キーの処理と同じ
 * システムの作業キューで行うと、その間のキーが遅れる */
K_MSGQ_DEFINE(audio_ops, sizeof(uint8_t), 8, 1);
K_THREAD_STACK_DEFINE(audio_stack, 1536);
static struct k_work_q audio_q;

static void run_audio(struct k_work *work) {
    uint8_t op;
    while (k_msgq_get(&audio_ops, &op, K_NO_WAIT) == 0) {
        op == OP_STOP ? finish() : start(op);
    }
}
static K_WORK_DEFINE(audio_work, run_audio);

static void audio_op(uint8_t op) {
    if (k_msgq_put(&audio_ops, &op, K_NO_WAIT) < 0) {
        LOG_ERR("audio op %u lost", op);
    }
    k_work_submit_to_queue(&audio_q, &audio_work);
}

static bool centering; /* 2 つのキーを同時に押している。システムの作業キューだけで読み書きする */

void iroha_center_send(bool pressed) {
    struct packet p = {.flags = FLAG_CENTER, .index = pressed, .uptime_ms = k_uptime_get_32()};
    centering = pressed;
    if (pressed) {
        audio_op(OP_STOP); /* 声のキーが先に押されていれば、もう始まっている */
    }
    enqueue(&p);
}

static int voice_key(const zmk_event_t *eh) {
    const struct zmk_keycode_state_changed *ev = as_zmk_keycode_state_changed(eh);
    if (ev && ev->usage_page == VOICE_PAGE && ev->keycode == VOICE_KEY) {
        if (!ev->state) {
            audio_op(OP_STOP);
        } else if (!centering && target && bt_gatt_is_subscribed(target, &iroha_service.attrs[2], BT_GATT_CCC_NOTIFY)) {
            audio_op(OP_START_MIC);
        }
    }
    return ZMK_EV_EVENT_BUBBLE;
}
ZMK_LISTENER(iroha_voice_key, voice_key);
ZMK_SUBSCRIPTION(iroha_voice_key, zmk_keycode_state_changed);

static uint32_t held;
static void release_held(struct k_work *work) {
    raise_zmk_keycode_state_changed_from_encoded(held, false, k_uptime_get());
    held = 0;
}
static K_WORK_DELAYABLE_DEFINE(release_work, release_held);

static void tap(uint32_t usage) {
    st.key_uptime_ms = k_uptime_get_32();
    raise_zmk_keycode_state_changed_from_encoded(usage, true, k_uptime_get());
    k_msleep(20);
    raise_zmk_keycode_state_changed_from_encoded(usage, false, k_uptime_get());
}

/* キーの遅れの試験。間隔に 0〜15ms の揺れを足し、接続の間隔（15ms）と足並みがそろわないようにする */
#define KEYS_MAX (PAYLOAD / 4)
static struct {
    uint32_t usage, at[KEYS_MAX];
    uint8_t count, done, interval;
    bool down;
} keys;
static void keys_step(struct k_work *work);
static K_WORK_DELAYABLE_DEFINE(keys_work, keys_step);

static void keys_step(struct k_work *work) {
    if (keys.down) {
        raise_zmk_keycode_state_changed_from_encoded(keys.usage, false, k_uptime_get());
        keys.down = false;
        if (keys.done < keys.count) {
            k_work_reschedule(&keys_work, K_MSEC(keys.interval * 10 - 20 + sys_rand32_get() % 16));
            return;
        }
        struct packet p = {.flags = FLAG_KEYS, .seq = keys.done, .uptime_ms = k_uptime_get_32()};
        memcpy(p.data, keys.at, sizeof(p.data));
        k_msgq_put(&packets, &p, K_NO_WAIT);
        return;
    }
    if (keys.done >= keys.count) {
        return;
    }
    keys.at[keys.done++] = k_uptime_get_32();
    raise_zmk_keycode_state_changed_from_encoded(keys.usage, true, k_uptime_get());
    keys.down = true;
    k_work_reschedule(&keys_work, K_MSEC(20));
}

static void run_commands(struct k_work *work) {
    struct command c;
    while (k_msgq_get(&commands, &c, K_NO_WAIT) == 0) {
        LOG_INF("op %u", c.op);
        switch (c.op) {
        case OP_STOP:
            keys.count = keys.done; /* 押しているキーは keys_step が離す */
            audio_op(OP_STOP);
            break;
        case OP_START_MIC:
        case OP_START_PATTERN:
            audio_op(c.op);
            break;
        case OP_GAIN:
            gain = MIN(c.arg[0], 80);
            break;
        case OP_CONN_PARAM:
            if (target) {
                int err = bt_conn_le_param_update(
                    target, BT_LE_CONN_PARAM(sys_get_le16(c.arg), sys_get_le16(c.arg + 2),
                                             sys_get_le16(c.arg + 4), 400));
                LOG_INF("conn param %d", err);
            }
            break;
        case OP_KEY:
            tap(sys_get_le32(c.arg));
            break;
        case OP_KEYS:
            if (!keys.down) {
                keys.usage = sys_get_le32(c.arg);
                keys.count = MIN(c.arg[4], KEYS_MAX);
                keys.interval = MAX(c.arg[5], 5);
                keys.done = 0;
                k_work_reschedule(&keys_work, K_NO_WAIT);
            }
            break;
        case OP_HOLD:
            if (!held) {
                held = sys_get_le32(c.arg);
                raise_zmk_keycode_state_changed_from_encoded(held, true, k_uptime_get());
                k_work_reschedule(&release_work, K_MSEC(sys_get_le16(c.arg + 4)));
            }
            break;
        case OP_SCROLL:
            LOG_INF("スクロールの受け側 %u", c.arg[0]);
            atomic_set(&scroll_host, MIN(c.arg[0], SCROLL_HOST_GLIDING));
            break;
        case OP_BOOTLOADER:
            bootmode_set(BOOT_MODE_TYPE_BOOTLOADER);
            k_msleep(100);
            sys_reboot(SYS_REBOOT_WARM);
            break;
        }
    }
}
static K_WORK_DEFINE(command_work, run_commands);

/* ---- GATT ---- */

static void ccc_changed(const struct bt_gatt_attr *attr, uint16_t value) {
    LOG_INF("notify %s", value == BT_GATT_CCC_NOTIFY ? "on" : "off");
    if (value != BT_GATT_CCC_NOTIFY) {
        atomic_set(&scroll_host, SCROLL_HOST_NONE);
        audio_op(OP_STOP); /* 受け側がいなくなったら録音をやめる */
    }
}

static ssize_t write_control(struct bt_conn *conn, const struct bt_gatt_attr *attr, const void *buf,
                             uint16_t len, uint16_t offset, uint8_t flags) {
    static const uint8_t arg_len[] = {0, 0, 0, 1, 6, 4, 0, 6, 6, 1};
    const uint8_t *b = buf;
    struct command c = {0};
    if (offset || len < 1 || b[0] >= ARRAY_SIZE(arg_len) || len != 1 + arg_len[b[0]]) {
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_ATTRIBUTE_LEN);
    }
    c.op = b[0];
    memcpy(c.arg, b + 1, len - 1);
    if (target != conn) {
        if (target) {
            bt_conn_unref(target);
        }
        target = bt_conn_ref(conn);
    }
    if (k_msgq_put(&commands, &c, K_NO_WAIT) < 0) {
        return BT_GATT_ERR(BT_ATT_ERR_INSUFFICIENT_RESOURCES);
    }
    k_work_submit(&command_work);
    return len;
}

static ssize_t read_status(struct bt_conn *conn, const struct bt_gatt_attr *attr, void *buf,
                           uint16_t len, uint16_t offset) {
    struct bt_conn_info info;
    struct status s = st;
    s.gain = gain;
    s.mtu = bt_gatt_get_mtu(conn);
    if (bt_conn_get_info(conn, &info) == 0) {
        s.interval = info.le.interval;
        s.latency = info.le.latency;
        s.tx_phy = info.le.phy->tx_phy;
        s.rx_phy = info.le.phy->rx_phy;
        s.tx_len = info.le.data_len->tx_max_len;
    }
    return bt_gatt_attr_read(conn, attr, buf, len, offset, &s, sizeof(s));
}

static ssize_t read_device(struct bt_conn *conn, const struct bt_gatt_attr *attr, void *buf,
                           uint16_t len, uint16_t offset) {
    return bt_gatt_attr_read(conn, attr, buf, len, offset, &device_info, sizeof(device_info));
}

BT_GATT_SERVICE_DEFINE(iroha_service, BT_GATT_PRIMARY_SERVICE(UUID_SERVICE),
                       BT_GATT_CHARACTERISTIC(UUID_AUDIO, BT_GATT_CHRC_NOTIFY, BT_GATT_PERM_NONE,
                                              NULL, NULL, NULL),
                       BT_GATT_CCC(ccc_changed,
                                   BT_GATT_PERM_READ_ENCRYPT | BT_GATT_PERM_WRITE_ENCRYPT),
                       BT_GATT_CHARACTERISTIC(UUID_CONTROL, BT_GATT_CHRC_WRITE,
                                              BT_GATT_PERM_WRITE_ENCRYPT, NULL, write_control, NULL),
                       BT_GATT_CHARACTERISTIC(UUID_STATUS, BT_GATT_CHRC_READ,
                                              BT_GATT_PERM_READ_ENCRYPT, read_status, NULL, NULL),
                       BT_GATT_CHARACTERISTIC(UUID_DEVICE, BT_GATT_CHRC_READ,
                                              BT_GATT_PERM_READ_ENCRYPT, read_device, NULL, NULL));

static void disconnected(struct bt_conn *conn, uint8_t reason) {
    if (conn != target) {
        return;
    }
    bt_conn_unref(target);
    target = NULL;
    atomic_set(&scroll_host, SCROLL_HOST_NONE);
    audio_op(OP_STOP);
}
BT_CONN_CB_DEFINE(iroha_conn_cb) = {.disconnected = disconnected};

static int init(void) {
    k_work_queue_start(&audio_q, audio_stack, K_THREAD_STACK_SIZEOF(audio_stack), 7, NULL);
    nrfx_pdm_config_t cfg = NRFX_PDM_DEFAULT_CONFIG(NRF_GPIO_PIN_MAP(1, 0), NRF_GPIO_PIN_MAP(0, 16));
    cfg.mode = NRF_PDM_MODE_MONO;
    cfg.edge = NRF_PDM_EDGE_LEFTFALLING;
    cfg.clock_freq = NRF_PDM_FREQ_1280K; /* 1.28MHz / 80 = 16kHz ちょうど */
    cfg.ratio = NRF_PDM_RATIO_80X;

    gpio_pin_configure_dt(&mic_power, GPIO_OUTPUT_INACTIVE | NRF_GPIO_DRIVE_S0H1);
    IRQ_CONNECT(DT_IRQN(DT_NODELABEL(pdm0)), 5, nrfx_isr, nrfx_pdm_0_irq_handler, 0);
    nrfx_err_t err = nrfx_pdm_init(&pdm, &cfg, pdm_handler);
    if (err != NRFX_SUCCESS) {
        LOG_ERR("pdm init 0x%08x", err);
        return -EIO;
    }
    return 0;
}
SYS_INIT(init, APPLICATION, 90);
