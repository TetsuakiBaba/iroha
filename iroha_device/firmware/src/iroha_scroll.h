#pragma once
#include <stdbool.h>
#include <stdint.h>

/* 滑らかなスクロール（2026-12-27）。HID のマウスは 1 目盛りずつしか回せないので、いろはがつながっていれば、本体の動きを
 * 音声と同じ通知で細かく送り、画面のスクロールと慣性はいろはが行う（iroha_audio.c の struct packet の並び。
 * 受ける側は IrohaDeviceScroll.swift） */
enum iroha_scroll_host {
    SCROLL_HOST_NONE,    /* いろはがいない・スクロールを出せない。HID の目盛りを使う */
    SCROLL_HOST_READY,
    SCROLL_HOST_GLIDING, /* 離したあとの慣性が続いている */
};
enum iroha_scroll_phase {
    SCROLL_BEGIN = 1,
    SCROLL_MOVE = 2,
    SCROLL_END = 3,  /* Enter を離した。speed の速さで慣性を始める（0 なら止まる） */
    SCROLL_BRAKE = 4, /* キーを押した。慣性を止める */
};

enum iroha_scroll_host iroha_scroll_host(void);
/* delta = 前に送ってからの動き（1/60 度）、speed = 速さ（0.1 度/秒）。右・下が正 */
void iroha_scroll_send(enum iroha_scroll_phase phase, bool horizontal, int16_t delta, int16_t speed);

/* 2 つのキーを同時に押した（true）・両方を離した（false）。どちらでも、いろはにポインタを画面の中央へ移してもらう
 * （2026-12-29）。押している間は録音しない */
void iroha_center_send(bool pressed);
