#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// All images are 640 x 480. Pass the address of the first green or grey byte.
// stride is in bytes, step is 4 for BGRA or 1 for grey. Coordinates have their
// origin at the upper-left edge of the upright sensor, in pixels.
enum { EB_EYE_COUNT = 12, EB_MAX_TAGS = 10 };
// Coarse, upright brightness samples on the nasal side of eye camera 2.
// Optional output has EB_PROFILE_COUNT bytes in row-major order.
enum {
  EB_PROFILE_X = 272, EB_PROFILE_Y = 208,
  EB_PROFILE_DX = 32, EB_PROFILE_DY = 8,
  EB_PROFILE_WIDTH = 8, EB_PROFILE_HEIGHT = 32,
  EB_PROFILE_COUNT = EB_PROFILE_WIDTH * EB_PROFILE_HEIGHT
};
int eb_eye(const uint8_t* base, int stride, int step, int rotated, int camera,
           double* out, uint8_t* profile);

// Automatic selection retains a reliable primary reflection. On a successful
// read, out[4] is -1 if the local-contrast fallback supplied the glint.
// The optional primary buffer receives the displaced bright fit when
// usable, otherwise EB_EYE_COUNT zeros.
// The remaining fields and optional profile have the same layout as eb_eye.
int eb_auto_eye(const uint8_t* base, int stride, int step, int rotated, int camera,
                double* out, uint8_t* profile, double* primary);

// One tracker per display and capture run. Pattern bytes are black (0) or
// white (nonzero), 8 x 8 per marker. Centers use normalized display
// coordinates. The cell size is in the same units as width and height.
// A NULL pattern selects four colored discs, diameter 8 cells, in row-major
// order. This mode requires BGRA frames and reports the matched fraction.
void* eb_surface(double width, double height, double cell, const uint8_t* patterns,
                 const double* centers, int count);
// Display outline by default. The optional calibration projection seeds a search.
// Neither the seed nor a previous pose is ever emitted without current pixel evidence.
void* eb_display(double width, double height, const double* seed,
                 const double* offsets);
// Opt in to fixed row assistance on a calibrated display.
void eb_fixed(void* tracker);
// After a successful BGRA tag read, measure top, bottom, left, right.
// Values are fractions of half the display width, -1 means unobserved.
void eb_measure_rim(void* tracker, double* offsets);
// After a direct tag fit, measure an exterior clip on the upper rim. Store
// its center and width in units of half the active display width.
int eb_measure_clip(void* tracker, double top, double* dimensions);
// Enable a fallback on an already seeded fixed-row tracker. This needs
// physical measurements from the same tagged setup.
void eb_calibrated_clip(void* tracker, double center, double width);
void eb_release(void* tracker);

// corners contains 10 x 4 ordered pairs in scene pixels, in the same order as
// the configured patterns. Missing detections use NaN.
// original is the optional 8-value display-to-camera homography (or NULL).
// out holds the same 8 coefficients and the measured marker agreement.
// 0 = lost, 1 = direct tag fit, 2 = partial tags, 3 = border tracking, 4 = corner dots,
// 5 = display fit (fraction of edges or confirmed row dots found).
int eb_track(void* tracker, const uint8_t* base, int stride, int step,
             int rotated, double time, const double* corners,
             const double* original, double* out);

#ifdef __cplusplus
}
#endif
