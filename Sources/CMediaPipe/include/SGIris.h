#ifndef SG_IRIS_H
#define SG_IRIS_H

#include <stddef.h>
#include <stdint.h>

typedef struct SGIris SGIris;

// Serial use only. The caller supplies the pinned MediaPipe C library and model.
SGIris *sg_iris_create(const char *library, const char *model,
                      char *message, size_t message_size);
void sg_iris_close(SGIris *iris);

// Input is an upright BGRA frame. Returns 1 with 12 measurements,
// 0 when the frame is unusable, and -1 on a runtime error.
//
// The layout matches FeatureLayout in GazeCore, so the two trackers are interchangeable:
// 0 intercept, 1-2 left eye offset, 3-4 right eye offset, 5-7 yaw/pitch/roll,
// 8-10 face centre and scale, 11 eyelid opening (mean of both eyes, centred on 0.27).
// A tracker that cannot measure a column must fail rather than emit a plausible filler:
// a zero here would be read by the fit as a real measurement.
int sg_iris_measure(SGIris *iris, const uint8_t *bgra, size_t stride,
                    int width, int height, int64_t milliseconds, double out[12]);

#endif
