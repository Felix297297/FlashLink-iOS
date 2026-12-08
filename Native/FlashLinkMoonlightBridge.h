// SPDX-License-Identifier: GPL-3.0-only
#ifndef FLASHLINK_MOONLIGHT_BRIDGE_H
#define FLASHLINK_MOONLIGHT_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*fl_ml_stage_cb)(int state, const char *stage_name, int error_code, void *ctx);
// state: 0=stageStarting, 1=stageComplete, 2=stageFailed, 3=connectionStarted,
//        4=connectionTerminated(error_code), 5=connectionStatusUpdate(error_code: 0=OK,1=POOR)
typedef void (*fl_ml_video_setup_cb)(int video_format, int width, int height, int fps, void *ctx);
typedef int (*fl_ml_video_frame_cb)(const uint8_t *annexb_bytes, int length, int frame_type, int frame_number, void *ctx);
typedef void (*fl_ml_audio_setup_cb)(int sample_rate, int channels, int samples_per_frame, void *ctx);
typedef void (*fl_ml_audio_pcm_cb)(const int16_t *pcm, int frame_count, int channels, void *ctx);
typedef void (*fl_ml_setting_cb)(int kind, uint32_t id, uint32_t status, uint32_t value, void *ctx);
// kind: 0=bitrate, 1=fps, 2=resolution, 3=cursor

typedef struct {
    fl_ml_stage_cb on_stage;
    fl_ml_video_setup_cb on_video_setup;
    fl_ml_video_frame_cb on_video_frame;
    fl_ml_audio_setup_cb on_audio_setup;
    fl_ml_audio_pcm_cb on_audio_pcm;
    fl_ml_setting_cb on_setting;
    void *ctx;
} fl_ml_callbacks;

/// Start Moonlight streaming session synchronously (call on background thread!).
/// Returns 0 on successful start (note: LiStartConnection returns when handshake completes or fails).
int fl_ml_start(const char *address,
                const char *server_info_app_version,
                const char *gfe_version,
                const char *rtsp_session_url,
                int server_codec_mode_support,
                int width,
                int height,
                int fps,
                int bitrate_kbps,
                int prefer_hevc,
                int streaming_remotely,
                const uint8_t *ri_key16,
                const uint8_t *ri_iv16,
                const fl_ml_callbacks *callbacks);

const char *fl_ml_last_error(void);

void fl_ml_stop(void);
void fl_ml_interrupt(void);
int fl_ml_get_rtt_ms(uint32_t *out_rtt_ms, uint32_t *out_variance_ms);

int fl_ml_send_mouse_move(int16_t dx, int16_t dy);
int fl_ml_send_mouse_position(int16_t x, int16_t y, int16_t ref_w, int16_t ref_h);
int fl_ml_send_mouse_button(int8_t action, int button);
int fl_ml_send_high_res_scroll(int16_t scroll_amount);
int fl_ml_send_keyboard(int16_t key_code, int8_t key_action, int8_t modifiers);
int fl_ml_send_utf8_text(const char *text, uint32_t len);
int fl_ml_send_controller(int16_t button_flags, uint8_t lt, uint8_t rt,
                          int16_t lx, int16_t ly, int16_t rx, int16_t ry);

int fl_ml_send_bitrate(uint32_t id, uint32_t kbps);
int fl_ml_send_fps(uint32_t id, uint32_t fps);
int fl_ml_send_resolution(uint32_t id, uint32_t width, uint32_t height);
int fl_ml_send_cursor(uint32_t id, uint32_t visibility);

#ifdef __cplusplus
}
#endif

#endif // FLASHLINK_MOONLIGHT_BRIDGE_H
