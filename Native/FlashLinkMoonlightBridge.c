// SPDX-License-Identifier: GPL-3.0-only
#include "FlashLinkMoonlightBridge.h"
#include "Limelight.h"

#include <opus_multistream.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static fl_ml_callbacks g_cb = {0};
static char g_last_error[512] = {0};
static char g_last_log[512] = {0};
static uint8_t *g_video_buf = NULL;
static size_t g_video_buf_cap = 0;

static OpusMSDecoder *g_opus = NULL;
static int16_t *g_pcm_buf = NULL;
static int g_opus_channels = 2;
static int g_opus_samples_per_frame = 240;

// ---- Video callbacks -------------------------------------------------------

static int vid_setup(int videoFormat, int width, int height, int redrawRate, void *context, int drFlags) {
    (void)context;
    (void)drFlags;
    if (g_cb.on_video_setup) {
        g_cb.on_video_setup(videoFormat, width, height, redrawRate, g_cb.ctx);
    }
    return 0;
}

static void vid_start(void) {}
static void vid_stop(void) {}

static void vid_cleanup(void) {
    free(g_video_buf);
    g_video_buf = NULL;
    g_video_buf_cap = 0;
}

static int vid_submit(PDECODE_UNIT decodeUnit) {
    if (!decodeUnit || decodeUnit->fullLength <= 0) return DR_OK;
    size_t needed = (size_t)decodeUnit->fullLength;
    if (needed > g_video_buf_cap) {
        size_t new_cap = needed + 65536;
        uint8_t *nb = (uint8_t *)realloc(g_video_buf, new_cap);
        if (!nb) return DR_NEED_IDR;
        g_video_buf = nb;
        g_video_buf_cap = new_cap;
    }
    size_t offset = 0;
    for (PLENTRY entry = decodeUnit->bufferList; entry != NULL; entry = entry->next) {
        if (entry->length > 0 && offset + (size_t)entry->length <= g_video_buf_cap) {
            memcpy(g_video_buf + offset, entry->data, (size_t)entry->length);
            offset += (size_t)entry->length;
        }
    }
    if (g_cb.on_video_frame && offset > 0) {
        return g_cb.on_video_frame(g_video_buf, (int)offset, decodeUnit->frameType, decodeUnit->frameNumber, g_cb.ctx);
    }
    return DR_OK;
}

// ---- Audio callbacks -------------------------------------------------------

static int aud_init(int audioConfiguration, const POPUS_MULTISTREAM_CONFIGURATION opusConfig, void *context, int arFlags) {
    (void)audioConfiguration;
    (void)context;
    (void)arFlags;
    int err = OPUS_OK;
    if (g_opus) {
        opus_multistream_decoder_destroy(g_opus);
        g_opus = NULL;
    }
    free(g_pcm_buf);
    g_pcm_buf = NULL;

    g_opus_channels = opusConfig->channelCount > 0 ? opusConfig->channelCount : 2;
    g_opus_samples_per_frame = opusConfig->samplesPerFrame > 0 ? opusConfig->samplesPerFrame : 240;

    g_opus = opus_multistream_decoder_create(
        opusConfig->sampleRate,
        g_opus_channels,
        opusConfig->streams,
        opusConfig->coupledStreams,
        opusConfig->mapping,
        &err);
    if (!g_opus || err != OPUS_OK) {
        return -1;
    }

    // Allocate for up to 120ms max Opus frame safety
    int max_samples = g_opus_samples_per_frame * 4;
    g_pcm_buf = (int16_t *)malloc((size_t)max_samples * (size_t)g_opus_channels * sizeof(int16_t));
    if (!g_pcm_buf) {
        opus_multistream_decoder_destroy(g_opus);
        g_opus = NULL;
        return -1;
    }

    if (g_cb.on_audio_setup) {
        g_cb.on_audio_setup(opusConfig->sampleRate, g_opus_channels, g_opus_samples_per_frame, g_cb.ctx);
    }
    return 0;
}

static void aud_start(void) {}
static void aud_stop(void) {}

static void aud_cleanup(void) {
    if (g_opus) {
        opus_multistream_decoder_destroy(g_opus);
        g_opus = NULL;
    }
    free(g_pcm_buf);
    g_pcm_buf = NULL;
}

static void aud_decode(char *sampleData, int sampleLength) {
    if (!g_opus || !g_pcm_buf) return;
    int maxFrames = (sampleData == NULL || sampleLength <= 0)
        ? g_opus_samples_per_frame
        : g_opus_samples_per_frame * 4;
    int frames = opus_multistream_decode(
        g_opus,
        sampleData ? (const unsigned char *)sampleData : NULL,
        sampleData ? sampleLength : 0,
        g_pcm_buf,
        maxFrames,
        0);
    if (frames > 0 && g_cb.on_audio_pcm) {
        g_cb.on_audio_pcm(g_pcm_buf, frames, g_opus_channels, g_cb.ctx);
    }
}

// ---- Connection listener callbacks -----------------------------------------

static void cl_stage_starting(int stage) {
    if (g_cb.on_stage) g_cb.on_stage(0, LiGetStageName(stage), 0, g_cb.ctx);
}

static void cl_stage_complete(int stage) {
    if (g_cb.on_stage) g_cb.on_stage(1, LiGetStageName(stage), 0, g_cb.ctx);
}

static void cl_stage_failed(int stage, int errorCode) {
    const char *name = LiGetStageName(stage);
    snprintf(g_last_error, sizeof(g_last_error), "%s (err %d) | %s",
             name ? name : "unknown", errorCode, g_last_log);
    if (g_cb.on_stage) g_cb.on_stage(2, name, errorCode, g_cb.ctx);
}

static void cl_connection_started(void) {
    if (g_cb.on_stage) g_cb.on_stage(3, "connected", 0, g_cb.ctx);
}

static void cl_connection_terminated(int errorCode) {
    if (g_cb.on_stage) g_cb.on_stage(4, "terminated", errorCode, g_cb.ctx);
}

static void cl_connection_status_update(int status) {
    if (g_cb.on_stage) g_cb.on_stage(5, "status", status, g_cb.ctx);
}

static void cl_log_message(const char *format, ...) {
    if (!format) return;
    char line[256];
    va_list args;
    va_start(args, format);
    vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    size_t len = strlen(line);
    while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
        line[--len] = '\0';
    }
    if (len == 0) return;
    // Keep the most recent non-empty log lines for diagnostics
    size_t cur = strlen(g_last_log);
    if (cur + len + 4 >= sizeof(g_last_log)) {
        snprintf(g_last_log, sizeof(g_last_log), "%s", line);
    } else if (cur > 0) {
        snprintf(g_last_log + cur, sizeof(g_last_log) - cur, " ; %s", line);
    } else {
        snprintf(g_last_log, sizeof(g_last_log), "%s", line);
    }
}

static void cl_bitrate_result(uint32_t id, uint32_t status, uint32_t kbps) {
    if (g_cb.on_setting) g_cb.on_setting(0, id, status, kbps, g_cb.ctx);
}

static void cl_fps_result(uint32_t id, uint32_t status, uint32_t fps) {
    if (g_cb.on_setting) g_cb.on_setting(1, id, status, fps, g_cb.ctx);
}

static void cl_resolution_result(uint32_t id, uint32_t status, uint32_t size) {
    if (g_cb.on_setting) g_cb.on_setting(2, id, status, size, g_cb.ctx);
}

static void cl_cursor_result(uint32_t id, uint32_t status, uint32_t visibility) {
    if (g_cb.on_setting) g_cb.on_setting(3, id, status, visibility, g_cb.ctx);
}

// ---- Public API ------------------------------------------------------------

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
                const fl_ml_callbacks *callbacks) {
    if (!address || !ri_key16 || !ri_iv16 || !callbacks) return -1;
    g_cb = *callbacks;
    g_last_error[0] = '\0';
    g_last_log[0] = '\0';

    SERVER_INFORMATION serverInfo;
    LiInitializeServerInformation(&serverInfo);
    serverInfo.address = address;
    serverInfo.serverInfoAppVersion = server_info_app_version ? server_info_app_version : "7.1.431.-1";
    serverInfo.serverInfoGfeVersion = gfe_version;
    serverInfo.rtspSessionUrl = rtsp_session_url;
    serverInfo.serverCodecModeSupport = server_codec_mode_support != 0
        ? server_codec_mode_support
        : (SCM_H264 | SCM_HEVC);

    STREAM_CONFIGURATION streamConfig;
    LiInitializeStreamConfiguration(&streamConfig);
    streamConfig.width = width;
    streamConfig.height = height;
    streamConfig.fps = fps;
    streamConfig.bitrate = bitrate_kbps;
    streamConfig.packetSize = streaming_remotely ? 1024 : 1392;
    streamConfig.streamingRemotely = streaming_remotely ? STREAM_CFG_REMOTE : STREAM_CFG_LOCAL;
    streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    streamConfig.supportedVideoFormats = prefer_hevc ? (VIDEO_FORMAT_H265 | VIDEO_FORMAT_H264) : VIDEO_FORMAT_H264;
    streamConfig.encryptionFlags = ENCFLG_ALL;
    streamConfig.colorSpace = COLORSPACE_REC_709;
    streamConfig.colorRange = COLOR_RANGE_LIMITED;
    memcpy(streamConfig.remoteInputAesKey, ri_key16, 16);
    memcpy(streamConfig.remoteInputAesIv, ri_iv16, 16);

    CONNECTION_LISTENER_CALLBACKS clCallbacks;
    LiInitializeConnectionCallbacks(&clCallbacks);
    clCallbacks.stageStarting = cl_stage_starting;
    clCallbacks.stageComplete = cl_stage_complete;
    clCallbacks.stageFailed = cl_stage_failed;
    clCallbacks.connectionStarted = cl_connection_started;
    clCallbacks.connectionTerminated = cl_connection_terminated;
    clCallbacks.connectionStatusUpdate = cl_connection_status_update;
    clCallbacks.logMessage = cl_log_message;
    clCallbacks.bitrateResult = cl_bitrate_result;
    clCallbacks.frameRateResult = cl_fps_result;
    clCallbacks.resolutionResult = cl_resolution_result;
    clCallbacks.cursorResult = cl_cursor_result;

    DECODER_RENDERER_CALLBACKS drCallbacks;
    LiInitializeVideoCallbacks(&drCallbacks);
    drCallbacks.setup = vid_setup;
    drCallbacks.start = vid_start;
    drCallbacks.stop = vid_stop;
    drCallbacks.cleanup = vid_cleanup;
    drCallbacks.submitDecodeUnit = vid_submit;
    // Use moonlight-common-c's dedicated video decode thread so AVSampleBufferDisplayLayer
    // submission never stalls the UDP video receive socket and drops packets.
    drCallbacks.capabilities = 0;

    AUDIO_RENDERER_CALLBACKS arCallbacks;
    LiInitializeAudioCallbacks(&arCallbacks);
    arCallbacks.init = aud_init;
    arCallbacks.start = aud_start;
    arCallbacks.stop = aud_stop;
    arCallbacks.cleanup = aud_cleanup;
    arCallbacks.decodeAndPlaySample = aud_decode;
    arCallbacks.capabilities = CAPABILITY_DIRECT_SUBMIT;

    return LiStartConnection(&serverInfo, &streamConfig, &clCallbacks, &drCallbacks, &arCallbacks, NULL, 0, NULL, 0);
}

const char *fl_ml_last_error(void) {
    return g_last_error;
}

void fl_ml_stop(void) {
    LiStopConnection();
}

void fl_ml_interrupt(void) {
    LiInterruptConnection();
}

int fl_ml_get_rtt_ms(uint32_t *out_rtt_ms, uint32_t *out_variance_ms) {
    uint32_t rtt = 0, var = 0;
    bool ok = LiGetEstimatedRttInfo(&rtt, &var);
    if (out_rtt_ms) *out_rtt_ms = rtt;
    if (out_variance_ms) *out_variance_ms = var;
    return ok ? 0 : -1;
}

int fl_ml_send_mouse_move(int16_t dx, int16_t dy) {
    return LiSendMouseMoveEvent(dx, dy);
}

int fl_ml_send_mouse_position(int16_t x, int16_t y, int16_t ref_w, int16_t ref_h) {
    return LiSendMousePositionEvent(x, y, ref_w, ref_h);
}

int fl_ml_send_mouse_button(int8_t action, int button) {
    return LiSendMouseButtonEvent((char)action, button);
}

int fl_ml_send_high_res_scroll(int16_t scroll_amount) {
    return LiSendHighResScrollEvent(scroll_amount);
}

int fl_ml_send_keyboard(int16_t key_code, int8_t key_action, int8_t modifiers) {
    return LiSendKeyboardEvent(key_code, (char)key_action, (char)modifiers);
}

int fl_ml_send_utf8_text(const char *text, uint32_t len) {
    return LiSendUtf8TextEvent(text, len);
}

int fl_ml_send_controller(int16_t button_flags, uint8_t lt, uint8_t rt,
                          int16_t lx, int16_t ly, int16_t rx, int16_t ry) {
    return LiSendControllerEvent(button_flags, lt, rt, lx, ly, rx, ry);
}

int fl_ml_send_bitrate(uint32_t id, uint32_t kbps) {
    return LiSendBitrateRequest(id, kbps);
}

int fl_ml_send_fps(uint32_t id, uint32_t fps) {
    return LiSendFrameRateRequest(id, fps);
}

int fl_ml_send_resolution(uint32_t id, uint32_t width, uint32_t height) {
    uint32_t packed = ((width & 0xFFFFu) << 16) | (height & 0xFFFFu);
    return LiSendResolutionRequest(id, packed);
}

int fl_ml_send_cursor(uint32_t id, uint32_t visibility) {
    return LiSendCursorRequest(id, visibility);
}
