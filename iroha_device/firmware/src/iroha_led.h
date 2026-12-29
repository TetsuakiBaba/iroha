#pragma once
#include <stdbool.h>

/* 録音を始めたら true、止めたら false（iroha_audio.c から呼ぶ） */
void iroha_led_listening(bool on);

/* 登録を消したことを、白の 1 秒の点灯で知らせる。そのあとは「つながっていない」の点滅を見せ直す（iroha_pairing.c） */
void iroha_led_pairing(void);
