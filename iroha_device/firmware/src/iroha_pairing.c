/*
 * パソコンの登録（ペアリング）を消す操作（iroha mic だけ。2026-12-26）。
 *
 * パソコン側で登録を削除すると、こちらに残った登録のせいで新しい登録を断ってしまい、つなぎ直せなくなる
 * （ZMK は登録済みのプロファイルへの新しい登録を受けない）。キーが 2 つしか無く ZMK の BT_CLR を割り当てられないので、
 * つながっていないときに 2 つのキーを同時に HOLD_MS 押し続けたら、登録を消して新しい登録を受け付ける。
 * つながっている間は何もしない（使っている途中で誤って消さないため）。消したら白を 1 秒点灯して知らせる。
 */
#include <zephyr/kernel.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/logging/log.h>

#include <zmk/ble.h>
#include <zmk/event_manager.h>
#include <zmk/events/position_state_changed.h>

#include "iroha_led.h"

LOG_MODULE_REGISTER(iroha_pairing, LOG_LEVEL_INF);

#define HOLD_MS 5000

static uint8_t held; /* 押しているキー（位置 0・1）のビット */

/* 登録が食い違っていると、暗号化できないままつながることがあるので、暗号化した接続だけを「つながっている」とみなす */
static void find_encrypted(struct bt_conn *conn, void *data) {
    struct bt_conn_info info;
    if (bt_conn_get_info(conn, &info) == 0 && info.state == BT_CONN_STATE_CONNECTED &&
        bt_conn_get_security(conn) >= BT_SECURITY_L2) {
        *(bool *)data = true;
    }
}

static void clear(struct k_work *work) {
    bool encrypted = false;
    bt_conn_foreach(BT_CONN_TYPE_LE, find_encrypted, &encrypted);
    if (encrypted) {
        LOG_INF("つながっているので登録は消さない");
        return;
    }
    LOG_INF("登録を消して、新しい登録を受け付ける");
    zmk_ble_clear_bonds();
    iroha_led_pairing();
}
static K_WORK_DELAYABLE_DEFINE(clear_work, clear);

static int on_key(const zmk_event_t *eh) {
    const struct zmk_position_state_changed *ev = as_zmk_position_state_changed(eh);
    if (ev != NULL && ev->position < 2) {
        WRITE_BIT(held, ev->position, ev->state);
        if (held == 3) {
            k_work_reschedule(&clear_work, K_MSEC(HOLD_MS));
        } else {
            k_work_cancel_delayable(&clear_work);
        }
    }
    return ZMK_EV_EVENT_BUBBLE;
}
ZMK_LISTENER(iroha_pairing, on_key);
ZMK_SUBSCRIPTION(iroha_pairing, zmk_position_state_changed);
