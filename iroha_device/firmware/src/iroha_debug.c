/*
 * 検証の間だけ使うもの:
 * - 異常終了したら場所を覚えて再起動し、起動のあとログに出す（ログは USB に出る前に止まると失われるため）
 * （1200bps で書き込みの状態にするのは iroha_bootloader.c に移した）
 */
#include <string.h>
#include <zephyr/kernel.h>
#include <soc.h>
#include <zephyr/drivers/uart.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/fatal.h>
#include <zephyr/retention/bootmode.h>
#include <zephyr/sys/reboot.h>
#include <zephyr/logging/log.h>

LOG_MODULE_REGISTER(iroha_debug, LOG_LEVEL_INF);

#define MAGIC 0x69726f6c
static __noinit struct {
    uint32_t magic, reason, pc, lr, psr, uptime, count;
    uint32_t lfclk, hfclk, rtc0, rtc1;
    char thread[24];
    uint8_t n;
    struct { char name[16]; uint8_t state; int8_t prio; uint32_t pc, lr, on; } t[24];
} crash;

/* 止まったときに各スレッドがどこにいたか（切り替わったときに積んだ値から） */
__unused static void note(const struct k_thread *t, void *unused) {
    if (crash.n >= ARRAY_SIZE(crash.t)) {
        return;
    }
    const char *name = k_thread_name_get((k_tid_t)t);
    strncpy(crash.t[crash.n].name, name ? name : "?", 15);
    crash.t[crash.n].name[15] = 0;
    crash.t[crash.n].state = t->base.thread_state;
    crash.t[crash.n].prio = t->base.prio;
    uint32_t sp = t->callee_saved.psp;
    bool ok = sp >= 0x20000000 && sp < 0x2003ffe0 && !(sp & 3);
    const uint32_t *f = (const uint32_t *)sp;
    crash.t[crash.n].pc = ok ? f[6] : sp;
    crash.t[crash.n].lr = ok ? f[5] : 0;
    crash.t[crash.n].on = (uint32_t)t->base.pended_on;
    crash.n++;
}

void k_sys_fatal_error_handler(unsigned int reason, const struct arch_esf *esf) {
    static bool again; /* この中で失敗したら、最初の記録を残したまま再起動する */
    if (again) {
        sys_reboot(SYS_REBOOT_WARM);
    }
    again = true;
    crash.count = crash.magic == MAGIC ? crash.count + 1 : 1;
    crash.magic = MAGIC;
    crash.reason = reason;
    crash.pc = esf ? esf->basic.pc : 0;
    crash.lr = esf ? esf->basic.lr : 0;
    crash.psr = esf ? esf->basic.xpsr : 0;
    crash.uptime = k_uptime_get_32();
    crash.lfclk = NRF_CLOCK->LFCLKSTAT;
    crash.hfclk = NRF_CLOCK->HFCLKSTAT;
    crash.rtc0 = NRF_RTC0->COUNTER;
    crash.rtc1 = NRF_RTC1->COUNTER;
    const char *name = k_thread_name_get(k_current_get());
    strncpy(crash.thread, name ? name : "?", sizeof(crash.thread) - 1);
    crash.thread[sizeof(crash.thread) - 1] = 0;
    sys_reboot(SYS_REBOOT_WARM);
}

static volatile uint32_t connected_at;
__unused static void on_connection(struct bt_conn *conn, void *unused) {
    struct bt_conn_info info;
    if (!connected_at && bt_conn_get_info(conn, &info) == 0 && info.state == BT_CONN_STATE_CONNECTED) {
        connected_at = k_uptime_get_32() | 1;
    }
}

static void watch(void) {
    if (crash.magic != MAGIC) {
        memset(&crash, 0, sizeof(crash));
    }
    for (int tick = 0;; tick++) {
        k_msleep(500);
#ifdef SNAPSHOT_AFTER_CONNECT /* つながった 2 秒後の全スレッドの様子を残して再起動する（調査用） */
        bt_conn_foreach(BT_CONN_TYPE_LE, on_connection, NULL);
        if (connected_at && k_uptime_get_32() - connected_at > 2000 && crash.magic != MAGIC) {
            k_thread_foreach_unlocked(note, NULL);
            crash.magic = MAGIC;
            crash.reason = 999; /* 異常終了ではなく、途中の様子 */
            crash.uptime = k_uptime_get_32() - connected_at;
            sys_reboot(SYS_REBOOT_WARM);
        }
#endif
        if (crash.magic == MAGIC && tick % 20 == 6) {
            LOG_ERR("前回の異常終了: reason %u pc 0x%08x lr 0x%08x psr 0x%08x thread %s uptime %u ms count %u",
                    crash.reason, crash.pc, crash.lr, crash.psr, crash.thread, crash.uptime, crash.count);
            LOG_ERR("LFCLKSTAT %08x HFCLKSTAT %08x RTC0 %u RTC1 %u", crash.lfclk, crash.hfclk, crash.rtc0, crash.rtc1);
            for (int i = 0; i < crash.n && i < ARRAY_SIZE(crash.t); i++) {
                LOG_ERR("  %s prio %d state 0x%02x pc 0x%08x lr 0x%08x on 0x%08x", crash.t[i].name, crash.t[i].prio,
                        crash.t[i].state, crash.t[i].pc, crash.t[i].lr, crash.t[i].on);
                k_msleep(30);
            }
        }
    }
}
K_THREAD_DEFINE(iroha_watch, 2048, watch, NULL, NULL, NULL, K_PRIO_COOP(1), 0, 0);
