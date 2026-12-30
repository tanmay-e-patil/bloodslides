#ifndef BLOODSLIDES_MACOS_WM_H
#define BLOODSLIDES_MACOS_WM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Accessibility permissions
int32_t bs_is_trusted(void);
int32_t bs_request_trust(void);

// Screen bounds (top-left AX coordinates)
void bs_get_screen_bounds(int32_t full_bleed, double *out_x, double *out_y, double *out_w, double *out_h);
void bs_get_parking_point(double *out_x, double *out_y);

// Window discovery snapshot
int32_t bs_poll_launch(uint8_t *name, int32_t cap, double *width);
int32_t bs_poll_window_changes(void);
int32_t bs_raise_window(uint64_t handle);
int32_t bs_refresh_windows(void);
uint64_t bs_window_id(int32_t idx);
int32_t bs_window_pid(int32_t idx);
int32_t bs_window_is_focused(int32_t idx);
int32_t bs_window_app_name(int32_t idx, uint8_t *buf, int32_t cap);
int32_t bs_window_title(int32_t idx, uint8_t *buf, int32_t cap);
void bs_window_frame(int32_t idx, double *x, double *y, double *w, double *h);

// Event-driven wakeup pipe for Blood ui.app Shell.fd
int32_t bs_wake_fd(void);
void bs_drain_wake_fd(void);

// Window manipulation
int32_t bs_set_window_frame(uint64_t handle, double x, double y, double w, double h);
void bs_begin_frame_batch(void);
void bs_stage_window_frame(uint64_t handle, double x, double y, double w, double h);
int32_t bs_commit_frame_batch(int32_t animate);
void bs_stage_park_window(uint64_t handle);
int32_t bs_commit_park_batch(void);
int32_t bs_poll_animation_done(void);
int32_t bs_get_window_frame_by_handle(uint64_t handle, double *x, double *y, double *w, double *h);
int32_t bs_focus_window(uint64_t handle);
int32_t bs_park_window(uint64_t handle);
void bs_restore_all_parked(void);

// Global hotkeys (CGEventTap) & trackpad swipe gestures
int32_t bs_register_hotkeys(void);
void bs_clear_hotkeys(void);
int32_t bs_bind_hotkey(uint32_t event_id, uint32_t keycode, uint32_t mod_mask);
void bs_set_slide_modifier_mask(uint32_t mod_mask);
void bs_set_trackpad_swipe_enabled(int32_t enabled);
int32_t bs_trackpad_conflict_state(void);
void bs_open_trackpad_settings(void);
int32_t bs_poll_hotkey(void);
void bs_set_paused(int32_t paused);
void bs_unregister_hotkeys(void);

// Floating Hex-style workspace switch HUD
void bs_show_workspace_hud(int32_t active_ws, uint64_t occupied_mask, const uint8_t *tray_csv, int32_t tray_len, const uint8_t *subtitle, int32_t subtitle_len, int32_t theme_change);

// macOS Menu Bar status item & theme state
void bs_update_menubar(int32_t active_ws, uint64_t occupied_mask, const uint8_t *tray_csv, int32_t tray_len);
void bs_raise_controls_window(void);
void bs_set_slide_muted(int32_t muted);
void bs_set_theme(int32_t is_hex, int32_t mode_code);
int32_t bs_local_hour(void);

// Launch at login (SMAppService)
int32_t bs_launch_at_login_state(void);
int32_t bs_set_launch_at_login(int32_t enabled);
int32_t bs_snapshot_animations_state(void);
int32_t bs_toggle_snapshot_animations(void);

// Headless daemon event loop, Unix socket IPC, and prewarmed settings helper
void bs_daemon_init(void);
int32_t bs_daemon_wait(int32_t timeout_ms);
void bs_daemon_shutdown(void);
void bs_open_settings_helper(void);
int32_t bs_ipc_poll_cmd(uint8_t *buf, int32_t cap);
int32_t bs_ipc_send_cmd(const uint8_t *cmd, int32_t len);
void bs_capture_shortcut(int32_t enabled);
int32_t bs_take_shortcut(void);
void bs_settings_init(void);
int32_t bs_settings_poll_event(void);

#ifdef __cplusplus
}
#endif

#endif
