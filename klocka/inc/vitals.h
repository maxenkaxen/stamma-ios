#ifndef CHARM_VITALS_H
#define CHARM_VITALS_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum {
    VITALS_PULSE = 1,
    VITALS_STRESS = 2,
    VITALS_BOTH = 3,
} VitalsMode;

typedef enum {
    VITALS_OK = 0,
    VITALS_NO_CONTACT = 1,
    VITALS_DENIED = 2,
    VITALS_UNSUPPORTED = 3,
    VITALS_CANCELLED = 4,
} VitalsStatus;

#define VITALS_FLAG_BPM     0x01u
#define VITALS_FLAG_STRESS  0x02u
#define VITALS_FLAG_HRV     0x04u
#define VITALS_FLAG_RMSSD   0x08u

#define VITALS_MAX_BPM_SAMPLES 32
#define VITALS_MAX_IBI         24

typedef struct {
    VitalsMode mode;
    uint16_t bpm_samples[VITALS_MAX_BPM_SAMPLES];
    int bpm_count;
    int last_bpm;
    int hrm_events;
    int contact_lost;

    int native_stress;
    bool has_native_stress;

    /* Optisk PPG-toppdetektor (50 Hz) för HRV/RMSSD när stressensor saknas. */
    bool ppg_ready;
    float ppg_dc;
    float ppg_smooth;
    float ppg_env;
    float ppg_prev1;
    float ppg_prev2;
    double ppg_prev_ms;
    double last_peak_ms;
    uint16_t ibi_ms[VITALS_MAX_IBI];
    int ibi_count;
} Vitals;

typedef struct {
    bool has_bpm;
    int bpm;
    bool has_stress;
    int stress;
    bool stress_from_hrv;
    bool has_rmssd;
    int rmssd_ms;
    int quality;
} VitalsResult;

void vitals_reset(Vitals *v, VitalsMode mode);
void vitals_push_hrm(Vitals *v, float bpm);
void vitals_push_stress(Vitals *v, float score);
/* Returnerar true när ett tydligt hjärtslag detekteras i PPG-signalen. */
bool vitals_push_ppg(Vitals *v, float sample, double time_ms);
bool vitals_ready(const Vitals *v, double elapsed_s);
double vitals_timeout(VitalsMode mode);
VitalsResult vitals_finish(const Vitals *v);
size_t vitals_encode(VitalsStatus status, const VitalsResult *r, uint8_t out[8]);
VitalsMode vitals_mode_from_text(const char *msg);
#endif
