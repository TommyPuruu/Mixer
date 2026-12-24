// Real-time audio processing for Mixer.
// Everything called from the audio I/O thread is allocation-free and lock-free
// (parameter hand-off uses a non-blocking try-lock).

#ifndef MIXER_DSP_H
#define MIXER_DSP_H

#include <CoreAudio/CoreAudioTypes.h>
#include <stdbool.h>

#define MX_MAX_SOURCES 32
#define MX_GRAPHIC_BANDS 10

/// Parameters for one output device. Gains are linear unless the name ends in DB.
typedef struct {
    int   sourceCount;                       ///< Process taps feeding the mix, in tap-list order.
    int   sourceBuffers[MX_MAX_SOURCES];     ///< AudioBuffers per tap: 1 interleaved, 2 non-interleaved.
    float sourceGain[MX_MAX_SOURCES];        ///< 0 … 2 per application.
    float masterGain;                        ///< Software master gain, applied after the EQ.
    bool  eqEnabled;
    float preampDB;
    float bassDB, midDB, trebleDB;           ///< Tone controls: low shelf, peak, high shelf.
    float bandDB[MX_GRAPHIC_BANDS];          ///< 10-band graphic equaliser.
    float balance;                           ///< -1 left … 0 centre … 1 right.
    float width;                             ///< Stereo width: 0 mono … 1 unchanged … 2 wide.
    bool  mono;
    bool  limiter;                           ///< Brick-wall limiter at -0.3 dBFS.
} MXParams;

typedef struct MXEngine MXEngine;

void      MXParamsInitDefault(MXParams *params);
MXEngine *MXEngineCreate(double sampleRate);
void      MXEngineDestroy(MXEngine *engine);
/// Main thread: publishes new parameters; the audio thread picks them up on its next cycle.
void      MXEngineSetParams(MXEngine *engine, const MXParams *params);
/// Audio thread: mixes the tap streams found at the end of `input` into `output`.
void      MXEngineRender(MXEngine *engine, const AudioBufferList *input, AudioBufferList *output);
/// Peak level (linear, decaying) of a source, or of the final output when `source` is -1.
float     MXEngineReadPeak(MXEngine *engine, int source);

/// Centre frequency of a graphic-EQ band (31 Hz … 16 kHz).
float     MXGraphicBandFrequency(int band);
/// Combined magnitude response of the EQ section at `frequency`, in dB (used for the curve).
double    MXEqualizerResponseDB(const MXParams *params, double sampleRate, double frequency);
/// Same, for many frequencies at once: the filters are designed only once.
void      MXEqualizerResponse(const MXParams *params, double sampleRate, const double *frequencies, double *outDB, int count);

#endif
