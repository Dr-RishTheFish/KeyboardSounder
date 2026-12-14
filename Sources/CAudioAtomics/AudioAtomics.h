#ifndef KS_AUDIO_ATOMICS_H
#define KS_AUDIO_ATOMICS_H

#include <stdbool.h>
#include <stdint.h>

#if !__has_feature(nullability)
#ifndef _Nonnull
#define _Nonnull
#endif
#ifndef _Nullable
#define _Nullable
#endif
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define KS_RING_CAPACITY 256u
#define KS_RING_MASK 255u
#define KS_INVALID_BANK_SLOT 0xFFFFu

/// Plain C POD voice trigger command passed lock-free from input capture to audio render.
typedef struct KSVoiceCommand {
    uint16_t bankSlot;
    uint16_t sampleIndex;
    uint8_t isMouse;
    uint8_t pad[3];
    float playbackRate;
    float gain;
    float panX;
    float posY;
} KSVoiceCommand;

/// Opaque single-producer / single-consumer ring buffer for KSVoiceCommand.
typedef struct KSSPSCRing KSSPSCRing;

/// Opaque lock-free real-time audio parameter state shared with the render callback.
typedef struct KSAudioParams KSAudioParams;

/// Allocates and initializes a cache-line padded SPSC ring buffer (capacity 256).
KSSPSCRing * _Nullable ks_ring_create(void);

/// Destroys a ring buffer created by ks_ring_create. Safe to call with NULL.
void ks_ring_destroy(KSSPSCRing * _Nullable ring);

/// Pushes one command onto the ring buffer (producer thread only). Returns false if full.
bool ks_ring_push(KSSPSCRing * _Nonnull ring, KSVoiceCommand command);

/// Pops one command from the ring buffer (consumer thread only). Returns false if empty.
bool ks_ring_pop(KSSPSCRing * _Nonnull ring, KSVoiceCommand * _Nonnull out_command);

/// Returns an approximate count of queued commands currently in the ring buffer.
uint32_t ks_ring_count(const KSSPSCRing * _Nonnull ring);

/// Allocates and initializes atomic audio parameters with default values.
KSAudioParams * _Nullable ks_params_create(void);

/// Destroys an audio parameter struct created by ks_params_create. Safe to call with NULL.
void ks_params_destroy(KSAudioParams * _Nullable params);

void ks_params_set_master_volume(KSAudioParams * _Nonnull params, float value);
float ks_params_get_master_volume(const KSAudioParams * _Nonnull params);

void ks_params_set_key_up_volume_ratio(KSAudioParams * _Nonnull params, float value);
float ks_params_get_key_up_volume_ratio(const KSAudioParams * _Nonnull params);

void ks_params_set_tone_x(KSAudioParams * _Nonnull params, float value);
float ks_params_get_tone_x(const KSAudioParams * _Nonnull params);

void ks_params_set_tone_y(KSAudioParams * _Nonnull params, float value);
float ks_params_get_tone_y(const KSAudioParams * _Nonnull params);

void ks_params_set_spatial_width(KSAudioParams * _Nonnull params, float value);
float ks_params_get_spatial_width(const KSAudioParams * _Nonnull params);

void ks_params_set_spatial_enabled(KSAudioParams * _Nonnull params, bool enabled);
bool ks_params_get_spatial_enabled(const KSAudioParams * _Nonnull params);

void ks_params_set_active_keyboard_bank_slot(KSAudioParams * _Nonnull params, uint16_t slot);
uint16_t ks_params_get_active_keyboard_bank_slot(const KSAudioParams * _Nonnull params);

void ks_params_set_active_mouse_bank_slot(KSAudioParams * _Nonnull params, uint16_t slot);
uint16_t ks_params_get_active_mouse_bank_slot(const KSAudioParams * _Nonnull params);

void ks_params_set_active_render_slot_mask(KSAudioParams * _Nonnull params, uint32_t mask);
uint32_t ks_params_get_active_render_slot_mask(const KSAudioParams * _Nonnull params);

#ifdef __cplusplus
}
#endif

#endif /* KS_AUDIO_ATOMICS_H */
