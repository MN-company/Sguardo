#include "SGIris.h"
#include "mediapipe/tasks/c/vision/face_landmarker/face_landmarker.h"

#include <dlfcn.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

struct SGIris {
    void *library;
    MpFaceLandmarkerPtr model;
    __typeof__(MpFaceLandmarkerClose) *close;
    __typeof__(MpFaceLandmarkerDetectForVideo) *detect;
    __typeof__(MpFaceLandmarkerCloseResult) *result_free;
    __typeof__(MpImageCreateFromUint8Data) *image_create;
    __typeof__(MpImageFree) *image_free;
    __typeof__(MpErrorFree) *error_free;
    uint8_t *rgb;
    size_t rgb_capacity;
};

static void set_message(char *out, size_t size, const char *text) {
    if (out && size) snprintf(out, size, "%s", text ? text : "MediaPipe unavailable");
}

SGIris *sg_iris_create(const char *library, const char *model,
                      char *message, size_t message_size) {
    SGIris *iris = calloc(1, sizeof(*iris));
    if (!iris) {
        set_message(message, message_size, "Out of memory");
        return NULL;
    }
    iris->library = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (!iris->library) {
        set_message(message, message_size, dlerror());
        sg_iris_close(iris);
        return NULL;
    }

    __typeof__(MpFaceLandmarkerCreate) *create = dlsym(iris->library, "MpFaceLandmarkerCreate");
    iris->close = dlsym(iris->library, "MpFaceLandmarkerClose");
    iris->detect = dlsym(iris->library, "MpFaceLandmarkerDetectForVideo");
    iris->result_free = dlsym(iris->library, "MpFaceLandmarkerCloseResult");
    iris->image_create = dlsym(iris->library, "MpImageCreateFromUint8Data");
    iris->image_free = dlsym(iris->library, "MpImageFree");
    iris->error_free = dlsym(iris->library, "MpErrorFree");
    if (!create || !iris->close || !iris->detect || !iris->result_free
        || !iris->image_create || !iris->image_free || !iris->error_free) {
        set_message(message, message_size, "Missing MediaPipe 1.3.0 C symbols");
        sg_iris_close(iris);
        return NULL;
    }

    struct MpFaceLandmarkerOptions options = {0};
    options.base_options.model_asset_path = model;
    options.base_options.delegate = MP_DELEGATE_CPU;
    options.running_mode = MP_RUNNING_MODE_VIDEO;
    options.num_faces = 2;
    options.min_face_detection_confidence = 0.5f;
    options.min_face_presence_confidence = 0.5f;
    options.min_tracking_confidence = 0.5f;
    options.output_facial_transformation_matrixes = true;

    char *error = NULL;
    if (create(&options, &iris->model, &error) != kMpOk || iris->model == NULL) {
        set_message(message, message_size, error);
        if (error) iris->error_free(error);
        sg_iris_close(iris);
        return NULL;
    }
    return iris;
}

void sg_iris_close(SGIris *iris) {
    if (!iris) return;
    if (iris->model) {
        char *error = NULL;
        iris->close(iris->model, &error);
        if (error) iris->error_free(error);
    }
    if (iris->library) dlclose(iris->library);
    free(iris->rgb);
    free(iris);
}

struct EyeSpec { int iris, first, last, upper, lower; };

static int eye(const struct MpNormalizedLandmark *p, int w, int h,
               struct EyeSpec spec, double out[2], double *aspect) {
    const struct MpNormalizedLandmark a = p[spec.first], b = p[spec.last];
    const double dx = (b.x - a.x) * w, dy = (b.y - a.y) * h;
    const double width = hypot(dx, dy);
    if (!isfinite(width) || width < 4) return 0;
    const double ux = dx / width, uy = dy / width;
    double aperture = (p[spec.lower].y - p[spec.upper].y) * h * ux
                    - (p[spec.lower].x - p[spec.upper].x) * w * uy;
    if (!isfinite(aperture) || aperture / width < 0.12) return 0;
    const double ix = (p[spec.iris].x - (a.x + b.x) / 2.0) * w;
    const double iy = (p[spec.iris].y - (a.y + b.y) / 2.0) * h;
    out[0] = (ix * ux + iy * uy) / width;
    out[1] = (iy * ux - ix * uy) / width;
    // The eyelid opening, normalised by the eye width. Vision exposes the same quantity and
    // it is the strongest vertical cue measured on real video (correlation -0.67 against the
    // vertical target, stronger than the pupil landmark itself). The value was already
    // computed here for the openness gate and then discarded; keeping it makes the two
    // trackers share one feature contract instead of one of them silently missing a column.
    if (aspect) *aspect = aperture / width;
    return 1;
}

static int extract(const MpFaceLandmarkerResult *result, int width, int height, double out[12]) {
    if (result->face_landmarks_count != 1 || !result->face_landmarks ||
        result->face_landmarks[0].landmarks_count != 478 ||
        result->facial_transformation_matrixes_count != 1 ||
        !result->facial_transformation_matrixes) return 0;
    const struct MpNormalizedLandmark *points = result->face_landmarks[0].landmarks;
    const struct MpMatrix mat = result->facial_transformation_matrixes[0];
    if (!points || !mat.data || mat.rows != 4 || mat.cols != 4) return 0;
    double leftAspect = 0, rightAspect = 0;
    if (!eye(points, width, height, (struct EyeSpec){468, 33, 133, 159, 145}, &out[1], &leftAspect) ||
        !eye(points, width, height, (struct EyeSpec){473, 362, 263, 386, 374}, &out[3], &rightAspect)) return 0;

    double rotation[3][3];
    for (int col = 0; col < 3; col++) {
        const float *column = mat.data + col * 4;
        double scale = hypot(hypot(column[0], column[1]), column[2]);
        if (!isfinite(scale) || scale < 1e-8) return 0;
        for (int row = 0; row < 3; row++) rotation[row][col] = column[row] / scale;
    }
    const double yaw = atan2(-rotation[2][0], hypot(rotation[0][0], rotation[1][0]));
    const double pitch = atan2(rotation[2][1], rotation[2][2]);
    const double roll = atan2(rotation[1][0], rotation[0][0]);
    if (fabs(yaw) >= 0.6 || fabs(pitch) >= 0.5 || fabs(roll) >= 0.4) return 0;

    double xmin = INFINITY, ymin = INFINITY, xmax = -INFINITY, ymax = -INFINITY;
    for (int i = 0; i < 468; i++) {
        if (!isfinite(points[i].x) || !isfinite(points[i].y)) return 0;
        xmin = fmin(xmin, points[i].x);
        ymin = fmin(ymin, points[i].y);
        xmax = fmax(xmax, points[i].x);
        ymax = fmax(ymax, points[i].y);
    }
    out[0] = 1;
    out[5] = yaw;
    out[6] = pitch;
    out[7] = roll;
    out[8] = (xmin + xmax) / 2 - 0.5;
    out[9] = (ymin + ymax) / 2 - 0.5;
    out[10] = xmax - xmin - 0.4;
    // Column 11: eyelid opening, centred on the same reference Vision uses so the two
    // extractors are interchangeable for the fit.
    out[11] = (leftAspect + rightAspect) / 2 - 0.27;
    for (int i = 0; i < 12; i++) if (!isfinite(out[i])) return 0;
    return 1;
}

int sg_iris_measure(SGIris *iris, const uint8_t *bgra, size_t stride,
                    int width, int height, int64_t milliseconds, double out[12]) {
    if (!iris || !bgra || !out || width < 1 || height < 1 || width > 8192 ||
        height > 8192 || stride < (size_t)width * 4) return -1;
    const size_t size = (size_t)width * height * 3;
    if (size > INT_MAX) return -1;
    if (size > iris->rgb_capacity) {
        uint8_t *next = realloc(iris->rgb, size);
        if (!next) return -1;
        iris->rgb = next;
        iris->rgb_capacity = size;
    }
    uint8_t *destination = iris->rgb;
    for (int y = 0; y < height; y++) {
        const uint8_t *source = bgra + (size_t)y * stride;
        for (int x = 0; x < width; x++, source += 4, destination += 3) {
            destination[0] = source[2];
            destination[1] = source[1];
            destination[2] = source[0];
        }
    }

    MpImagePtr image = NULL;
    char *error = NULL;
    MpStatus status = iris->image_create(kMpImageFormatSrgb, width, height, iris->rgb,
                                         (int)size, &image, &error);
    if (status != kMpOk || !image) {
        if (error) iris->error_free(error);
        return -1;
    }
    MpFaceLandmarkerResult result = {0};
    status = iris->detect(iris->model, image, NULL, milliseconds, &result, &error);
    iris->image_free(image);
    if (status != kMpOk) {
        if (error) iris->error_free(error);
        return -1;
    }
    int valid = extract(&result, width, height, out);
    iris->result_free(&result);
    return valid;
}
