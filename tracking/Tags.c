#include "Tags.h"
#include "apriltag.h"
#include "tag16h5.h"
#include <string.h>
typedef struct {
    apriltag_family_t *family;
    apriltag_detector_t *detector;
} TagState;

void *tags_create(void) {
    TagState *s = calloc(1,sizeof(*s));
    s->family = tag16h5_create();
    s->detector = apriltag_detector_create();
    apriltag_detector_add_family_bits(s->detector,s->family,0);
    s->detector->quad_decimate = 1;
    s->detector->nthreads = 2;
    return s;
}
void tags_free(void *state) {
    TagState *s = state;
    apriltag_detector_destroy(s->detector);
    tag16h5_destroy(s->family);
    free(s);
}
void tags_pattern(int tag, uint8_t *pattern) {
    apriltag_family_t *f = tag16h5_create();
    image_u8_t *im = apriltag_to_image(f,tag);
    for(int y=0;y<8;y++) memcpy(pattern+y*8,im->buf+y*im->stride,8);
    image_u8_destroy(im);
    tag16h5_destroy(f);
}
// Each row contains tag ID, margin and four decoded corners starting bottom left.
int tags_find(void *state,uint8_t *bgra,int width,int height,int stride,int rotated,double *out) {
    TagState *s = state;
    image_u8_t *gray = image_u8_create(width,height);
    for(int y=0;y<height;y++) {
        uint8_t *src = bgra + (rotated ? height-y-1 : y)*stride;
        uint8_t *dst = gray->buf + y*gray->stride;
        for(int x=0;x<width;x++) dst[x] = src[(rotated ? width-x-1 : x)*4+1];
    }
    zarray_t *z = apriltag_detector_detect(s->detector,gray);
    int n=0;
    for(int i=0;i<zarray_size(z) && n<20;i++) {
        apriltag_detection_t *d;
        zarray_get(z,i,&d);
        if(d->id>=10 || d->decision_margin<15 || d->hamming) continue;
        double *row = out+10*n++;
        row[0]=d->id; row[1]=d->decision_margin;
        for(int j=0;j<4;j++){
            row[2+2*j]=d->p[j][0]/width;
            row[3+2*j]=d->p[j][1]/height;
        }
    }
    apriltag_detections_destroy(z);
    image_u8_destroy(gray);
    return n;
}
