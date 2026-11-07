/* Hang watch (diagnostic, 2026-11-07): the Pico 2 W froze three times within 1-4 minutes of playing with a
 * controller (Bluetooth and on the cable), with nothing on the debug UART. This finds out what it is stuck on.
 *
 * A task just above idle priority counts a heartbeat every 100 ms. A timer interrupt checks it every second; when it
 * has not moved for 3 s, every second (at most 20 times per hang) the interrupt writes straight to the UART:
 *   - the tick count (does the scheduler still run?),
 *   - the task that was running when the interrupt came, and where it was (PC and LR from its stack frame: look them
 *     up with addr2line in the .elf),
 *   - who holds the SPI bus, the SD card lock and the telnet mirror lock (a deadlock shows as two holders waiting).
 * If nothing at all is printed, interrupts are off (a spin with interrupts disabled). Stack overflow and out-of-heap
 * hooks print the same way. Raw UART writes, never printf: printf takes locks that a hung task may hold. */
#include <stdio.h>
#include <string.h>

#include "FreeRTOS.h"
#include "task.h"
#include "semphr.h"
#include "pico/time.h"
#include "hardware/uart.h"

SemaphoreHandle_t mcu_hw_spi_lock_handle(void);   /* mcu_hw.c */
SemaphoreHandle_t sdc_lock_handle(void);          /* sdc.c */
SemaphoreHandle_t telnetd_tee_lock_handle(void);  /* telnetd.c */

#define START_AFTER_MS 20000   /* boot (FPGA, card, WiFi) keeps tasks busy for a while */
#define STUCK_S        3
#define REPORTS_MAX    20

static volatile uint32_t beat;
static uint32_t last_beat, stuck_s, reports;
static repeating_timer_t timer;

static void raw(const char *s) {
  uart_puts(uart_get_instance(PICO_DEFAULT_UART), s);
}

static const char *holder(SemaphoreHandle_t m) {
  if(!m) return "?";
  TaskHandle_t t = xSemaphoreGetMutexHolderFromISR(m);
  return t ? pcTaskGetName(t) : "-";
}

static bool check(repeating_timer_t *t) {
  (void)t;
  uint32_t b = beat;
  if(b != last_beat) {
    if(stuck_s >= STUCK_S) raw("\r\nHANGWATCH: running again\r\n");
    last_beat = b;
    stuck_s = 0;
    reports = 0;
    return true;
  }
  if(++stuck_s < STUCK_S || reports >= REPORTS_MAX) return true;
  reports++;

  uint32_t psp, *frame;
  __asm volatile("mrs %0, psp" : "=r"(psp));
  frame = (uint32_t *)psp;
  TaskHandle_t cur = xTaskGetCurrentTaskHandle();
  char line[200];
  snprintf(line, sizeof line,
           "\r\nHANGWATCH %lus: tick %lu, running '%s' pc %08lx lr %08lx, spi held by '%s', sd by '%s', tee by '%s'\r\n",
           (unsigned long)stuck_s, (unsigned long)xTaskGetTickCountFromISR(), cur ? pcTaskGetName(cur) : "?",
           (unsigned long)frame[6], (unsigned long)frame[5], holder(mcu_hw_spi_lock_handle()),
           holder(sdc_lock_handle()), holder(telnetd_tee_lock_handle()));
  raw(line);
  return true;
}

static void beat_task(void *p) {
  (void)p;
  vTaskDelay(pdMS_TO_TICKS(START_AFTER_MS));
  last_beat = beat;
  add_repeating_timer_ms(1000, check, NULL, &timer);
  raw("HANGWATCH: watching\r\n");
  for(;;) {
    beat++;
    vTaskDelay(pdMS_TO_TICKS(100));
  }
}

void hangwatch_start(void) {
  xTaskCreate(beat_task, "hangwatch", 256, NULL, tskIDLE_PRIORITY + 1, NULL);
}

void vApplicationStackOverflowHook(TaskHandle_t t, char *name) {
  (void)t;
  char line[96];
  snprintf(line, sizeof line, "\r\nHANGWATCH: STACK OVERFLOW in task '%s'\r\n", name ? name : "?");
  raw(line);
  for(;;) tight_loop_contents();
}

void vApplicationMallocFailedHook(void) {
  TaskHandle_t cur = xTaskGetCurrentTaskHandle();
  char line[96];
  snprintf(line, sizeof line, "\r\nHANGWATCH: out of heap in task '%s'\r\n", cur ? pcTaskGetName(cur) : "?");
  raw(line);
}
