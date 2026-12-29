/*
 * USB のシリアルを 1200bps で開かれたら書き込みの状態にする（XIAO にはリセットボタンが無いので、Mac から書き込むため。
 * flash-serial.sh が使う）。iroha mic・iroha key・iroha_probe のどれにも入れる。
 * 2026-12-18 まで iroha_debug.c（iroha_probe だけ）にあり、iroha mic に入れ忘れて Mac から書き込めなくなった。
 */
#include <zephyr/kernel.h>
#include <zephyr/drivers/uart.h>
#include <zephyr/retention/bootmode.h>
#include <zephyr/sys/reboot.h>

static const struct device *const ports[] = {
    DEVICE_DT_GET(DT_NODELABEL(board_cdc_acm_uart)),
    DEVICE_DT_GET(DT_NODELABEL(snippet_zmk_usb_logging_uart)),
};

static void watch(void) {
    for (;;) {
        k_msleep(500);
        for (int i = 0; i < ARRAY_SIZE(ports); i++) {
            uint32_t baud = 0;
            if (device_is_ready(ports[i]) &&
                uart_line_ctrl_get(ports[i], UART_LINE_CTRL_BAUD_RATE, &baud) == 0 && baud == 1200) {
                bootmode_set(BOOT_MODE_TYPE_BOOTLOADER);
                sys_reboot(SYS_REBOOT_WARM);
            }
        }
    }
}
K_THREAD_DEFINE(iroha_bootloader, 1024, watch, NULL, NULL, NULL, K_PRIO_PREEMPT(10), 0, 0);
