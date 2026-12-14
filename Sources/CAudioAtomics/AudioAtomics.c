#include "AudioAtomics.h"

#include <stdatomic.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(sizeof(KSVoiceCommand) == 24, "KSVoiceCommand must remain 24 bytes");
_Static_assert((KS_RING_CAPACITY & KS_RING_MASK) == 0u, "Ring capacity must be a power of 2");

struct KSSPSCRing {
    _Alignas(64) _Atomic uint32_t head;
    _Alignas(64) _Atomic uint32_t tail;
    _Alignas(64) KSVoiceCommand buffer[KS_RING_CAPACITY];
};

struct KSAudioParams {
    _Atomic float masterVolume;
    _Atomic float keyUpVolumeRatio;
    _Atomic float toneX;
    _Atomic float toneY;
    _Atomic float spatialWidth;
    _Atomic bool spatialEnabled;
    _Atomic uint16_t activeKeyboardBankSlot;
    _Atomic uint16_t activeMouseBankSlot;
    _Atomic uint32_t activeRenderSlotMask;
};

KSSPSCRing * _Nullable ks_ring_create(void) {
    size_t raw_size = sizeof(KSSPSCRing);
    size_t aligned_size = (raw_size + 63u) & ~(size_t)63u;
    KSSPSCRing *ring = (KSSPSCRing *)aligned_alloc(64u, aligned_size);
    if (!ring) {
        return NULL;
    }
    memset(ring, 0, aligned_size);
    atomic_init(&ring->head, 0u);
    atomic_init(&ring->tail, 0u);
    return ring;
}

void ks_ring_destroy(KSSPSCRing * _Nullable ring) {
    free(ring);
}

bool ks_ring_push(KSSPSCRing * _Nonnull ring, KSVoiceCommand command) {
    if (!ring) {
        return false;
    }
    uint32_t head = atomic_load_explicit(&ring->head, memory_order_relaxed);
    uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_acquire);
    if ((head - tail) >= KS_RING_CAPACITY) {
        return false;
    }
    ring->buffer[head & KS_RING_MASK] = command;
    atomic_store_explicit(&ring->head, head + 1u, memory_order_release);
    return true;
}

bool ks_ring_pop(KSSPSCRing * _Nonnull ring, KSVoiceCommand * _Nonnull out_command) {
    if (!ring || !out_command) {
        return false;
    }
    uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_relaxed);
    uint32_t head = atomic_load_explicit(&ring->head, memory_order_acquire);
    if (tail == head) {
        return false;
    }
    *out_command = ring->buffer[tail & KS_RING_MASK];
    atomic_store_explicit(&ring->tail, tail + 1u, memory_order_release);
    return true;
}

uint32_t ks_ring_count(const KSSPSCRing * _Nonnull ring) {
    if (!ring) {
        return 0u;
    }
    uint32_t head = atomic_load_explicit(&((KSSPSCRing *)ring)->head, memory_order_acquire);
    uint32_t tail = atomic_load_explicit(&((KSSPSCRing *)ring)->tail, memory_order_acquire);
    return head - tail;
}

KSAudioParams * _Nullable ks_params_create(void) {
    KSAudioParams *params = (KSAudioParams *)calloc(1u, sizeof(KSAudioParams));
    if (!params) {
        return NULL;
    }
    atomic_init(&params->masterVolume, 0.8f);
    atomic_init(&params->keyUpVolumeRatio, 0.55f);
    atomic_init(&params->toneX, 0.0f);
    atomic_init(&params->toneY, 0.0f);
    atomic_init(&params->spatialWidth, 0.65f);
    atomic_init(&params->spatialEnabled, true);
    atomic_init(&params->activeKeyboardBankSlot, (uint16_t)KS_INVALID_BANK_SLOT);
    atomic_init(&params->activeMouseBankSlot, (uint16_t)KS_INVALID_BANK_SLOT);
    atomic_init(&params->activeRenderSlotMask, 0u);
    return params;
}

void ks_params_destroy(KSAudioParams * _Nullable params) {
    free(params);
}

void ks_params_set_master_volume(KSAudioParams * _Nonnull params, float value) {
    if (params) {
        atomic_store_explicit(&params->masterVolume, value, memory_order_release);
    }
}

float ks_params_get_master_volume(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return 0.0f;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->masterVolume, memory_order_acquire);
}

void ks_params_set_key_up_volume_ratio(KSAudioParams * _Nonnull params, float value) {
    if (params) {
        atomic_store_explicit(&params->keyUpVolumeRatio, value, memory_order_release);
    }
}

float ks_params_get_key_up_volume_ratio(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return 0.0f;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->keyUpVolumeRatio, memory_order_acquire);
}

void ks_params_set_tone_x(KSAudioParams * _Nonnull params, float value) {
    if (params) {
        atomic_store_explicit(&params->toneX, value, memory_order_release);
    }
}

float ks_params_get_tone_x(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return 0.0f;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->toneX, memory_order_acquire);
}

void ks_params_set_tone_y(KSAudioParams * _Nonnull params, float value) {
    if (params) {
        atomic_store_explicit(&params->toneY, value, memory_order_release);
    }
}

float ks_params_get_tone_y(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return 0.0f;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->toneY, memory_order_acquire);
}

void ks_params_set_spatial_width(KSAudioParams * _Nonnull params, float value) {
    if (params) {
        atomic_store_explicit(&params->spatialWidth, value, memory_order_release);
    }
}

float ks_params_get_spatial_width(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return 0.0f;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->spatialWidth, memory_order_acquire);
}

void ks_params_set_spatial_enabled(KSAudioParams * _Nonnull params, bool enabled) {
    if (params) {
        atomic_store_explicit(&params->spatialEnabled, enabled, memory_order_release);
    }
}

bool ks_params_get_spatial_enabled(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return false;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->spatialEnabled, memory_order_acquire);
}

void ks_params_set_active_keyboard_bank_slot(KSAudioParams * _Nonnull params, uint16_t slot) {
    if (params) {
        atomic_store_explicit(&params->activeKeyboardBankSlot, slot, memory_order_release);
    }
}

uint16_t ks_params_get_active_keyboard_bank_slot(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return (uint16_t)KS_INVALID_BANK_SLOT;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->activeKeyboardBankSlot, memory_order_acquire);
}

void ks_params_set_active_mouse_bank_slot(KSAudioParams * _Nonnull params, uint16_t slot) {
    if (params) {
        atomic_store_explicit(&params->activeMouseBankSlot, slot, memory_order_release);
    }
}

uint16_t ks_params_get_active_mouse_bank_slot(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return (uint16_t)KS_INVALID_BANK_SLOT;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->activeMouseBankSlot, memory_order_acquire);
}

void ks_params_set_active_render_slot_mask(KSAudioParams * _Nonnull params, uint32_t mask) {
    if (params) {
        atomic_store_explicit(&params->activeRenderSlotMask, mask, memory_order_release);
    }
}

uint32_t ks_params_get_active_render_slot_mask(const KSAudioParams * _Nonnull params) {
    if (!params) {
        return 0u;
    }
    return atomic_load_explicit(&((KSAudioParams *)params)->activeRenderSlotMask, memory_order_acquire);
}
