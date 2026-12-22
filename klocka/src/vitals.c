#include "vitals.h"
#include <math.h>
#include <string.h>

void vitals_reset(Vitals *v, VitalsMode mode) {
    memset(v, 0, sizeof *v);
    v->mode = mode;
    v->native_stress = -1;
}

VitalsMode vitals_mode_from_text(const char *msg) {
    if (!msg || !*msg) return VITALS_BOTH;
    if (msg[0] == 'P' || msg[0] == 'p') return VITALS_PULSE;
    if (msg[0] == 'S' || msg[0] == 's') return VITALS_STRESS;
    return VITALS_BOTH;
}

void vitals_push_hrm(Vitals *v, float bpm) {
    ++v->hrm_events;
    if (bpm >= 35.f && bpm <= 220.f) {
        int val = (int)(bpm + .5f);
        v->last_bpm = val;
        if (v->bpm_count < VITALS_MAX_BPM_SAMPLES) {
            v->bpm_samples[v->bpm_count++] = (uint16_t)val;
        } else {
            memmove(v->bpm_samples, v->bpm_samples + 1,
                    (VITALS_MAX_BPM_SAMPLES - 1) * sizeof v->bpm_samples[0]);
            v->bpm_samples[VITALS_MAX_BPM_SAMPLES - 1] = (uint16_t)val;
        }
    } else if (bpm <= -9.f) {
        ++v->contact_lost;
    }
}

void vitals_push_stress(Vitals *v, float score) {
    if (score >= 0.f && score <= 100.f) {
        v->native_stress = (int)(score + .5f);
        v->has_native_stress = true;
    }
}

static uint16_t median_u16(const uint16_t *src, int n) {
    uint16_t buf[VITALS_MAX_BPM_SAMPLES];
    if (n <= 0) return 0;
    if (n > VITALS_MAX_BPM_SAMPLES) n = VITALS_MAX_BPM_SAMPLES;
    memcpy(buf, src, (size_t)n * sizeof buf[0]);
    for (int i = 1; i < n; ++i) {
        uint16_t key = buf[i];
        int j = i - 1;
        while (j >= 0 && buf[j] > key) {
            buf[j + 1] = buf[j];
            --j;
        }
        buf[j + 1] = key;
    }
    return buf[n / 2];
}

/* Enkel bandbass + adaptiv tröskel på grön LED-PPG (~50 Hz) för att hitta
   hjärtslag och räkna ut slag-till-slag-intervall (IBI) i millisekunder. */
bool vitals_push_ppg(Vitals *v, float sample, double time_ms) {
    if (!isfinite(sample) || sample <= 0.f) return false;
    if (!v->ppg_ready) {
        v->ppg_ready = true;
        v->ppg_dc = sample;
        v->ppg_smooth = 0.f;
        v->ppg_env = 0.f;
        v->ppg_prev1 = 0.f;
        v->ppg_prev2 = 0.f;
        v->ppg_prev_ms = time_ms;
        return false;
    }
    double dt = time_ms - v->ppg_prev_ms;
    if (dt < 5.0) return false;
    if (dt > 500.0) {
        v->ppg_dc = sample;
        v->ppg_smooth = 0.f;
        v->ppg_prev1 = 0.f;
        v->ppg_prev2 = 0.f;
        v->ppg_prev_ms = time_ms;
        return false;
    }

    float a_dc = (float)(dt / (dt + 420.0));
    v->ppg_dc += (sample - v->ppg_dc) * a_dc;
    float ac = sample - v->ppg_dc;

    float a_lp = (float)(dt / (dt + 45.0));
    float cur = v->ppg_smooth + (ac - v->ppg_smooth) * a_lp;
    v->ppg_smooth = cur;

    float mag = fabsf(cur);
    float a_env = mag > v->ppg_env ? 0.16f : 0.025f;
    v->ppg_env += (mag - v->ppg_env) * a_env;

    bool beat = false;
    float thresh = v->ppg_env * 0.45f;
    /* Lokalt maximum vid föregående prov med minst 320 ms spärrtid (~187 BPM). */
    if (v->ppg_prev1 > v->ppg_prev2 && v->ppg_prev1 >= cur &&
        v->ppg_prev1 > thresh && v->ppg_env > 1.0f) {
        double peak_ms = v->ppg_prev_ms;
        if (v->last_peak_ms > 0.0) {
            double ibi = peak_ms - v->last_peak_ms;
            if (ibi >= 320.0) {
                beat = true;
                v->last_peak_ms = peak_ms;
                if (ibi <= 1650.0) {
                    bool ok = true;
                    if (v->ibi_count >= 3) {
                        uint16_t med = median_u16(v->ibi_ms, v->ibi_count);
                        double diff = fabs(ibi - (double)med);
                        if (diff > (double)med * 0.28) ok = false;
                    }
                    if (ok) {
                        uint16_t ms = (uint16_t)(ibi + 0.5);
                        if (v->ibi_count < VITALS_MAX_IBI) {
                            v->ibi_ms[v->ibi_count++] = ms;
                        } else {
                            memmove(v->ibi_ms, v->ibi_ms + 1,
                                    (VITALS_MAX_IBI - 1) * sizeof v->ibi_ms[0]);
                            v->ibi_ms[VITALS_MAX_IBI - 1] = ms;
                        }
                    }
                }
            }
        } else {
            beat = true;
            v->last_peak_ms = peak_ms;
        }
    }

    v->ppg_prev2 = v->ppg_prev1;
    v->ppg_prev1 = cur;
    v->ppg_prev_ms = time_ms;
    return beat;
}

double vitals_timeout(VitalsMode mode) {
    return mode == VITALS_PULSE ? 14.0 : 16.0;
}

bool vitals_ready(const Vitals *v, double elapsed_s) {
    if (v->mode == VITALS_PULSE) {
        return elapsed_s >= 4.0 && v->bpm_count >= 3;
    }
    bool have_bpm = v->bpm_count >= 3 || v->ibi_count >= 5;
    if (v->has_native_stress && elapsed_s >= 5.0 &&
        (v->mode == VITALS_STRESS || have_bpm)) {
        return true;
    }
    if (elapsed_s >= 10.0 && v->ibi_count >= 9 &&
        (v->mode == VITALS_STRESS || have_bpm)) {
        return true;
    }
    return false;
}

static bool compute_rmssd(const Vitals *v, int *out_rmssd, int *out_bpm) {
    if (v->ibi_count < 6) return false;
    uint16_t med = median_u16(v->ibi_ms, v->ibi_count);
    if (med < 320 || med > 1650) return false;

    double sum_sq = 0.0;
    double sum_ibi = 0.0;
    int pairs = 0;
    int kept = 0;
    uint16_t prev = 0;
    bool has_prev = false;
    for (int i = 0; i < v->ibi_count; ++i) {
        uint16_t cur = v->ibi_ms[i];
        if (fabs((double)cur - (double)med) > (double)med * 0.25) {
            has_prev = false;
            continue;
        }
        sum_ibi += (double)cur;
        ++kept;
        if (has_prev) {
            double d = (double)cur - (double)prev;
            sum_sq += d * d;
            ++pairs;
        }
        prev = cur;
        has_prev = true;
    }
    if (pairs < 5 || kept < 6) return false;
    double rmssd = sqrt(sum_sq / (double)pairs);
    if (rmssd < 1.0) rmssd = 1.0;
    if (rmssd > 250.0) rmssd = 250.0;
    *out_rmssd = (int)(rmssd + 0.5);
    *out_bpm = (int)(60000.0 / (sum_ibi / (double)kept) + 0.5);
    return true;
}

VitalsResult vitals_finish(const Vitals *v) {
    VitalsResult r;
    memset(&r, 0, sizeof r);

    if (v->bpm_count > 0) {
        r.bpm = (int)median_u16(v->bpm_samples, v->bpm_count);
        r.has_bpm = r.bpm >= 35 && r.bpm <= 220;
    }

    int rmssd = 0, ppg_bpm = 0;
    if (compute_rmssd(v, &rmssd, &ppg_bpm)) {
        r.has_rmssd = true;
        r.rmssd_ms = rmssd;
        if (!r.has_bpm && ppg_bpm >= 35 && ppg_bpm <= 220) {
            r.bpm = ppg_bpm;
            r.has_bpm = true;
        }
    }

    if (v->has_native_stress) {
        r.has_stress = true;
        r.stress = v->native_stress;
        r.stress_from_hrv = false;
    } else if (r.has_rmssd) {
        /* Logaritmisk skalning av RMSSD (ca 8–95 ms) till 1–100 i stressnivå. */
        float norm = (logf((float)r.rmssd_ms) - 2.1f) / (4.55f - 2.1f);
        if (norm < 0.f) norm = 0.f;
        if (norm > 1.f) norm = 1.f;
        int score = (int)((1.f - norm) * 100.f + 0.5f);
        if (score < 1) score = 1;
        if (score > 100) score = 100;
        r.has_stress = true;
        r.stress = score;
        r.stress_from_hrv = true;
    }

    int q = v->bpm_count * 12 + v->ibi_count * 6 + (v->has_native_stress ? 40 : 0);
    if (q > 100) q = 100;
    r.quality = q;
    return r;
}

size_t vitals_encode(VitalsStatus status, const VitalsResult *r, uint8_t out[8]) {
    memset(out, 0, 8);
    out[0] = 0x20;
    out[1] = (uint8_t)status;
    if (status == VITALS_OK && r) {
        uint8_t flags = 0;
        if (r->has_bpm && r->bpm >= 35 && r->bpm <= 220) {
            flags |= VITALS_FLAG_BPM;
            out[3] = (uint8_t)r->bpm;
        }
        if (r->has_stress && r->stress >= 0 && r->stress <= 100) {
            flags |= VITALS_FLAG_STRESS;
            if (r->stress_from_hrv) flags |= VITALS_FLAG_HRV;
            out[4] = (uint8_t)r->stress;
        }
        if (r->has_rmssd && r->rmssd_ms > 0) {
            uint16_t ms = r->rmssd_ms > 65535 ? 65535 : (uint16_t)r->rmssd_ms;
            flags |= VITALS_FLAG_RMSSD;
            out[5] = (uint8_t)(ms & 0xFFu);
            out[6] = (uint8_t)(ms >> 8);
        }
        out[2] = flags;
        out[7] = (uint8_t)(r->quality < 0 ? 0 : r->quality > 100 ? 100 : r->quality);
    }
    return 8;
}
