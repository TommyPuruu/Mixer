#include "MixerDSP.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include <os/lock.h>

#define MX_FILTERS (3 + MX_GRAPHIC_BANDS)
#define MX_CHUNK 1024
#define MX_CEILING 0.9661f   /* -0.3 dBFS */

typedef struct { float b0, b1, b2, a1, a2; bool active; } Coef;
typedef struct { float z1, z2; } State;

struct MXEngine {
    double sampleRate;
    os_unfair_lock lock;
    bool dirty;
    MXParams pending;
    Coef pendingCoef[MX_FILTERS];

    MXParams p;                       /* audio thread only */
    Coef coef[MX_FILTERS];
    State state[2][MX_FILTERS];
    float gain[MX_MAX_SOURCES];       /* smoothed values */
    float master, preamp;
    float limiterGain, limiterRelease;
    float meterDecay;
    _Atomic float peak[MX_MAX_SOURCES + 1];
    float mixL[MX_CHUNK], mixR[MX_CHUNK];
};

static const float kBands[MX_GRAPHIC_BANDS] = { 31.25f, 62.5f, 125, 250, 500, 1000, 2000, 4000, 8000, 16000 };

float MXGraphicBandFrequency(int band) {
    return (band >= 0 && band < MX_GRAPHIC_BANDS) ? kBands[band] : 0;
}

void MXParamsInitDefault(MXParams *p) {
    memset(p, 0, sizeof *p);
    p->masterGain = 1;
    p->width = 1;
    p->limiter = true;
    for (int i = 0; i < MX_MAX_SOURCES; i++) { p->sourceGain[i] = 1; p->sourceBuffers[i] = 1; }
}

/* ---- RBJ cookbook biquads ---- */

enum { LOW_SHELF, PEAK, HIGH_SHELF };

static Coef design(int type, double fs, double f0, double gainDB, double q) {
    Coef c = { 1, 0, 0, 0, 0, false };
    if (fabs(gainDB) < 0.01 || fs <= 0) return c;
    if (f0 > fs * 0.45) f0 = fs * 0.45;
    double A = pow(10, gainDB / 40), w = 2 * M_PI * f0 / fs, cw = cos(w), sw = sin(w);
    double b0, b1, b2, a0, a1, a2;
    if (type == PEAK) {
        double alpha = sw / (2 * q);
        b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A;
        a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A;
    } else {
        double alpha = sw / 2 * sqrt(2), sa = 2 * sqrt(A) * alpha;   /* shelf slope S = 1 */
        if (type == LOW_SHELF) {
            b0 = A * ((A + 1) - (A - 1) * cw + sa); b1 = 2 * A * ((A - 1) - (A + 1) * cw); b2 = A * ((A + 1) - (A - 1) * cw - sa);
            a0 = (A + 1) + (A - 1) * cw + sa;       a1 = -2 * ((A - 1) + (A + 1) * cw);    a2 = (A + 1) + (A - 1) * cw - sa;
        } else {
            b0 = A * ((A + 1) + (A - 1) * cw + sa); b1 = -2 * A * ((A - 1) + (A + 1) * cw); b2 = A * ((A + 1) + (A - 1) * cw - sa);
            a0 = (A + 1) - (A - 1) * cw + sa;       a1 = 2 * ((A - 1) - (A + 1) * cw);      a2 = (A + 1) - (A - 1) * cw - sa;
        }
    }
    c.b0 = (float)(b0 / a0); c.b1 = (float)(b1 / a0); c.b2 = (float)(b2 / a0);
    c.a1 = (float)(a1 / a0); c.a2 = (float)(a2 / a0); c.active = true;
    return c;
}

static void designAll(const MXParams *p, double fs, Coef out[MX_FILTERS]) {
    out[0] = design(LOW_SHELF, fs, 105, p->bassDB, 0.707);
    out[1] = design(PEAK, fs, 1000, p->midDB, 0.7);
    out[2] = design(HIGH_SHELF, fs, 9000, p->trebleDB, 0.707);
    for (int i = 0; i < MX_GRAPHIC_BANDS; i++) out[3 + i] = design(PEAK, fs, kBands[i], p->bandDB[i], 1.41);
    if (!p->eqEnabled) for (int i = 0; i < MX_FILTERS; i++) out[i].active = false;
}

static double magnitude(const Coef *c, double w) {
    if (!c->active) return 1;
    double cr = cos(w), ci = -sin(w), c2r = cos(2 * w), c2i = -sin(2 * w);
    double nr = c->b0 + c->b1 * cr + c->b2 * c2r, ni = c->b1 * ci + c->b2 * c2i;
    double dr = 1 + c->a1 * cr + c->a2 * c2r, di = c->a1 * ci + c->a2 * c2i;
    return sqrt((nr * nr + ni * ni) / (dr * dr + di * di));
}

void MXEqualizerResponse(const MXParams *p, double fs, const double *frequencies, double *outDB, int count) {
    Coef c[MX_FILTERS];
    designAll(p, fs, c);
    for (int k = 0; k < count; k++) {
        double w = 2 * M_PI * frequencies[k] / fs, m = 1;
        for (int i = 0; i < MX_FILTERS; i++) m *= magnitude(&c[i], w);
        outDB[k] = p->eqEnabled ? 20 * log10(m) + p->preampDB : 0;
    }
}

double MXEqualizerResponseDB(const MXParams *p, double fs, double f) {
    double dB;
    MXEqualizerResponse(p, fs, &f, &dB, 1);
    return dB;
}

/* ---- Engine ---- */

MXEngine *MXEngineCreate(double sampleRate) {
    MXEngine *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    e->sampleRate = sampleRate > 0 ? sampleRate : 48000;
    e->lock = OS_UNFAIR_LOCK_INIT;
    MXParamsInitDefault(&e->p);
    MXParamsInitDefault(&e->pending);
    designAll(&e->p, e->sampleRate, e->coef);
    for (int i = 0; i < MX_MAX_SOURCES; i++) e->gain[i] = 1;
    e->master = 1; e->preamp = 1; e->limiterGain = 1;
    e->limiterRelease = (float)(1 - exp(-1 / (0.08 * e->sampleRate)));
    e->meterDecay = (float)exp(-MX_CHUNK / (0.3 * e->sampleRate));
    return e;
}

void MXEngineDestroy(MXEngine *e) { free(e); }

void MXEngineSetParams(MXEngine *e, const MXParams *p) {
    Coef c[MX_FILTERS];
    designAll(p, e->sampleRate, c);           /* expensive part outside the lock */
    os_unfair_lock_lock(&e->lock);
    e->pending = *p;
    memcpy(e->pendingCoef, c, sizeof c);
    e->dirty = true;
    os_unfair_lock_unlock(&e->lock);
}

float MXEngineReadPeak(MXEngine *e, int source) {
    int i = source < 0 ? MX_MAX_SOURCES : source;
    if (i > MX_MAX_SOURCES) return 0;
    return atomic_load_explicit(&e->peak[i], memory_order_relaxed);
}

static void meter(MXEngine *e, int slot, float value) {
    float old = atomic_load_explicit(&e->peak[slot], memory_order_relaxed) * e->meterDecay;
    atomic_store_explicit(&e->peak[slot], value > old ? value : old, memory_order_relaxed);
}

static inline float ramp(float from, float to, unsigned n) { return n ? (to - from) / (float)n : 0; }

static void pickUpParams(MXEngine *e) {
    if (!os_unfair_lock_trylock(&e->lock)) return;   /* never block the audio thread */
    if (e->dirty) {
        for (int i = 0; i < MX_FILTERS; i++)
            if (e->pendingCoef[i].active && !e->coef[i].active) { e->state[0][i] = (State){0}; e->state[1][i] = (State){0}; }
        e->p = e->pending;
        memcpy(e->coef, e->pendingCoef, sizeof e->coef);
        e->dirty = false;
    }
    os_unfair_lock_unlock(&e->lock);
}

/* Reads `frames` frames of source buffers starting at buffer `b` and adds them, ramped, to the mix. */
static float accumulate(MXEngine *e, const AudioBufferList *in, unsigned b, int nbuf, unsigned offset, unsigned frames, float g0, float g1) {
    const AudioBuffer *A = &in->mBuffers[b];
    const AudioBuffer *B = nbuf > 1 ? &in->mBuffers[b + 1] : NULL;
    unsigned chA = A->mNumberChannels ? A->mNumberChannels : 1;
    if (!A->mData) return 0;
    unsigned availA = A->mDataByteSize / (sizeof(float) * chA);
    unsigned avail = availA;
    if (B && B->mData) { unsigned availB = B->mDataByteSize / sizeof(float); if (availB < avail) avail = availB; }
    if (offset >= avail) return 0;
    if (frames > avail - offset) frames = avail - offset;
    const float *a = (const float *)A->mData, *bd = (B && B->mData) ? (const float *)B->mData : NULL;
    float step = ramp(g0, g1, frames), g = g0, peak = 0;
    for (unsigned i = 0; i < frames; i++, g += step) {
        unsigned f = offset + i;
        float l, r;
        if (bd)            { l = a[f * chA]; r = bd[f]; }
        else if (chA >= 2) { l = a[f * chA]; r = a[f * chA + 1]; }
        else               { l = r = a[f]; }
        float m = fabsf(l) > fabsf(r) ? fabsf(l) : fabsf(r);
        if (m > peak) peak = m;
        e->mixL[i] += l * g; e->mixR[i] += r * g;
    }
    return peak * g1;
}

static void processChunk(MXEngine *e, const AudioBufferList *in, unsigned firstTap, unsigned offset, unsigned n) {
    const MXParams *p = &e->p;
    memset(e->mixL, 0, n * sizeof(float));
    memset(e->mixR, 0, n * sizeof(float));

    unsigned b = firstTap;
    for (int s = 0; s < p->sourceCount && s < MX_MAX_SOURCES; s++) {
        int nbuf = p->sourceBuffers[s] > 1 ? 2 : 1;
        float target = p->sourceGain[s];
        if (b + (unsigned)nbuf <= in->mNumberBuffers) {
            float pk = accumulate(e, in, b, nbuf, offset, n, e->gain[s], target);
            meter(e, s, pk);
        }
        e->gain[s] = target;
        b += (unsigned)nbuf;
    }

    float *L = e->mixL, *R = e->mixR;
    if (p->eqEnabled) {
        float pre = powf(10, p->preampDB / 20), step = ramp(e->preamp, pre, n), g = e->preamp;
        for (unsigned i = 0; i < n; i++, g += step) { L[i] *= g; R[i] *= g; }
        e->preamp = pre;
        for (int f = 0; f < MX_FILTERS; f++) {
            const Coef c = e->coef[f];
            if (!c.active) continue;
            for (int ch = 0; ch < 2; ch++) {
                float *x = ch ? R : L, z1 = e->state[ch][f].z1, z2 = e->state[ch][f].z2;
                for (unsigned i = 0; i < n; i++) {        /* transposed direct form II */
                    float in0 = x[i], y = c.b0 * in0 + z1;
                    z1 = c.b1 * in0 - c.a1 * y + z2;
                    z2 = c.b2 * in0 - c.a2 * y;
                    x[i] = y;
                }
                e->state[ch][f].z1 = z1; e->state[ch][f].z2 = z2;
            }
        }
    }

    bool spatial = p->mono || fabsf(p->width - 1) > 0.001f || fabsf(p->balance) > 0.001f;
    if (spatial) {
        float w = p->mono ? 0 : p->width;
        float gl = p->balance > 0 ? 1 - p->balance : 1, gr = p->balance < 0 ? 1 + p->balance : 1;
        for (unsigned i = 0; i < n; i++) {
            float mid = (L[i] + R[i]) * 0.5f, side = (L[i] - R[i]) * 0.5f * w;
            L[i] = (mid + side) * gl; R[i] = (mid - side) * gr;
        }
    }

    float step = ramp(e->master, p->masterGain, n), g = e->master, peak = 0;
    for (unsigned i = 0; i < n; i++, g += step) {
        float l = L[i] * g, r = R[i] * g;
        if (p->limiter) {
            float m = fabsf(l) > fabsf(r) ? fabsf(l) : fabsf(r);
            float want = m * e->limiterGain > MX_CEILING ? MX_CEILING / m : 1;
            if (want < e->limiterGain) e->limiterGain = want;                       /* instant attack */
            else e->limiterGain += (1 - e->limiterGain) * e->limiterRelease;         /* smooth release */
            l *= e->limiterGain; r *= e->limiterGain;
        }
        l = l > 1 ? 1 : (l < -1 ? -1 : l);                                           /* safety clip */
        r = r > 1 ? 1 : (r < -1 ? -1 : r);
        L[i] = l; R[i] = r;
        float m = fabsf(l) > fabsf(r) ? fabsf(l) : fabsf(r);
        if (m > peak) peak = m;
    }
    e->master = p->masterGain;
    meter(e, MX_MAX_SOURCES, peak);
}

static unsigned outputChannels(const AudioBufferList *out) {
    unsigned n = 0;
    for (unsigned b = 0; b < out->mNumberBuffers; b++) n += out->mBuffers[b].mNumberChannels;
    return n;
}

static void writeChunk(MXEngine *e, AudioBufferList *out, unsigned offset, unsigned n) {
    bool monoOut = outputChannels(out) == 1;
    unsigned global = 0;
    for (unsigned b = 0; b < out->mNumberBuffers; b++) {
        AudioBuffer *buf = &out->mBuffers[b];
        unsigned ch = buf->mNumberChannels ? buf->mNumberChannels : 1;
        float *d = (float *)buf->mData;
        if (!d) { global += ch; continue; }
        unsigned avail = buf->mDataByteSize / (sizeof(float) * ch);
        for (unsigned c = 0; c < ch; c++, global++) {
            for (unsigned i = 0; i < n && offset + i < avail; i++) {
                float v = monoOut ? (e->mixL[i] + e->mixR[i]) * 0.5f
                        : global == 0 ? e->mixL[i] : global == 1 ? e->mixR[i] : 0;
                d[(offset + i) * ch + c] = v;
            }
        }
    }
}

void MXEngineRender(MXEngine *e, const AudioBufferList *in, AudioBufferList *out) {
    if (!e || !out || out->mNumberBuffers == 0) return;
    pickUpParams(e);
    const AudioBuffer *first = &out->mBuffers[0];
    unsigned ch = first->mNumberChannels ? first->mNumberChannels : 1;
    unsigned frames = first->mDataByteSize / (sizeof(float) * ch);

    unsigned tapBuffers = 0;
    for (int s = 0; s < e->p.sourceCount && s < MX_MAX_SOURCES; s++) tapBuffers += e->p.sourceBuffers[s] > 1 ? 2 : 1;
    unsigned inBuffers = in ? in->mNumberBuffers : 0;
    if (!in || tapBuffers > inBuffers) {                         /* streams not ready: output silence */
        for (unsigned b = 0; b < out->mNumberBuffers; b++)
            if (out->mBuffers[b].mData) memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);
        return;
    }
    unsigned firstTap = inBuffers - tapBuffers;                  /* taps follow the sub-devices' inputs */
    for (unsigned offset = 0; offset < frames; offset += MX_CHUNK) {
        unsigned n = frames - offset < MX_CHUNK ? frames - offset : MX_CHUNK;
        processChunk(e, in, firstTap, offset, n);
        writeChunk(e, out, offset, n);
    }
}
