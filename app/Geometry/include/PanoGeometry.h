// Lines up small copies of photos with OpenCV. Plain C, so no OpenCV type reaches Swift.
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const uint16_t *gray;   // brightness, width * height, no padding
    int32_t width, height;
    double focal;           // in pixels of this small copy; 0 when unknown
} PanoFrame;

/// A straight ray R * (u / focal, v / focal, 1) lands at (u, v) * (1 + bend * (u^2 + v^2) / reach^2) from the middle of the
/// picture, where reach is from the middle to a corner. x runs right, y down.
typedef struct {
    double R[9];            // row by row
    double focal;
    double bend;            // lens distortion: below 0 is barrel, above 0 pincushion
} PanoCamera;

typedef struct {
    int32_t fewestPoints;   // features in the plainest frame
    int32_t weakestLink;    // agreeing features tying the loosest frame to its best neighbour
    double rms;             // how far agreeing features land apart, in small-copy pixels
    double pointSeconds, pairSeconds, turnSeconds;      // finding features, matching them, and working out the turns
} PanoReport;

enum { PANO_OK = 0, PANO_TOO_PLAIN = 1, PANO_NOT_CONNECTED = 2, PANO_NO_SOLUTION = 3, PANO_STOPPED = 4, PANO_ERROR = -1 };

/// Asked between steps whether to give up. May be null.
typedef bool (*PanoStop)(void);
/// Looks for up to `points` features in each frame, shrunk to `edge` pixels along its longer side if it's bigger.
int32_t pano_solve(const PanoFrame *frames, int32_t count, int32_t edge, int32_t points, PanoCamera *cameras, PanoReport *report, PanoStop stopped);

/// Which frames show the same place: links[i * count + j] is the number of agreeing features, 0 when i and j don't belong together. Quick, for small copies.
int32_t pano_links(const PanoFrame *frames, int32_t count, int32_t *links);

typedef struct {
    float *rgb;             // width * height * 3, 0...1
    uint8_t *mask;          // in: 255 where the frame has picture. out: 255 where this frame is used
    int32_t x, y, width, height;
} PanoLayer;

/// Chooses which frame each pixel comes from, cutting where the frames agree best.
int32_t pano_seams(PanoLayer *layers, int32_t count);

typedef struct {
    int32_t x, y;           // in: a place on the cut
    float contrast;         // out: how much there is to see
    float step;             // out: jump in tone from the first picture to the second, right at the cut
    float oneWay;           // out: 0 for leaves or waves, 1 when all edges run the same way
    float shift;            // out: how far lines are broken, across their direction, in pixels
    float matchHere, matchBest;         // out: likeness as placed, and after mending that shift, -1...1
    float sharpFirst, sharpSecond;      // out: fine detail in each picture
} PanoSpot;

/// Looks at what a person would see along a cut between two overlapping pictures. Every spot needs PANO_SPOT_REACH pixels on all sides.
enum { PANO_SPOT_HALF = 12, PANO_SPOT_SEARCH = 8, PANO_SPOT_REACH = 20 };
int32_t pano_check(const float *a, const float *b, int32_t width, int32_t height, PanoSpot *spots, int32_t count);

/// How far a picture is turned clockwise, in degrees, going by its long straight edges: most of them should be level or upright.
/// `strength` is near 0 when there are none to go by. `gray` is width * height bytes.
int32_t pano_tilt(const uint8_t *gray, int32_t width, int32_t height, double *degrees, double *strength);

/// Where the sky could be, going by light alone. `rgb` is width * height * 3, plain light with white at 1. `mask` gets 255 where it's as bright
/// as the brightest part up there and not yellow, also between branches. `x` and `y` get the middle of the widest smooth piece.
int32_t pano_sky(const float *rgb, int32_t width, int32_t height, uint8_t *mask, int32_t *x, int32_t *y);

#ifdef __cplusplus
}
#endif
