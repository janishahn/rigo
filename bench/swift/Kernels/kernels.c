#include "kernels.h"

#include <arm_neon.h>
#include <math.h>

/// exp(x) to about 1 ulp for x in [-87, 0] (Cephes expf): 2^n * p(r) with x = n ln 2 + r.
static inline float32x4_t exp4(float32x4_t x) {
    x = vmaxq_f32(x, vdupq_n_f32(-87.0f));
    float32x4_t n = vrndnq_f32(vmulq_n_f32(x, 1.44269504088896341f));
    float32x4_t r = vfmsq_n_f32(x, n, 0.693359375f);
    r = vfmsq_n_f32(r, n, -2.12194440e-4f);
    float32x4_t p = vdupq_n_f32(1.9875691500e-4f);
    p = vfmaq_f32(vdupq_n_f32(1.3981999507e-3f), p, r);
    p = vfmaq_f32(vdupq_n_f32(8.3334519073e-3f), p, r);
    p = vfmaq_f32(vdupq_n_f32(4.1665795894e-2f), p, r);
    p = vfmaq_f32(vdupq_n_f32(1.6666665459e-1f), p, r);
    p = vfmaq_f32(vdupq_n_f32(5.0000001201e-1f), p, r);
    p = vfmaq_f32(vaddq_f32(r, vdupq_n_f32(1.0f)), p, vmulq_f32(r, r));
    int32x4_t e = vshlq_n_s32(vaddq_s32(vcvtq_s32_f32(n), vdupq_n_s32(127)), 23);
    return vmulq_f32(p, vreinterpretq_f32_s32(e));
}

float lse_f16(const _Float16 *x, int n) {
    // Blocks of 16 whose maximum is more than `skip` below the row maximum add under 8193 e^-skip < 4e-7 of the
    // sum; they are left out.
    const float skip = 24.0f;
    int blocks = n / 16, body = 16 * blocks;
    _Float16 block_max[blocks > 0 ? blocks : 1];
    float16x8_t m = vdupq_n_f16(-INFINITY);
    for (int i = 0; i < blocks; i++) {
        float16x8_t b = vmaxq_f16(vld1q_f16((const float16_t *)x + 16 * i), vld1q_f16((const float16_t *)x + 16 * i + 8));
        block_max[i] = vmaxvq_f16(b);
        m = vmaxq_f16(m, b);
    }
    float top = blocks > 0 ? (float)vmaxvq_f16(m) : -INFINITY;
    for (int k = body; k < n; k++) top = fmaxf(top, (float)x[k]);
    int kept[blocks > 0 ? blocks : 1], count = 0;
    for (int i = 0; i < blocks; i++) {
        kept[count] = i;
        count += (float)block_max[i] >= top - skip;
    }
    float32x4_t shift = vdupq_n_f32(top);
    float32x4_t s0 = vdupq_n_f32(0), s1 = s0, s2 = s0, s3 = s0;
    for (int j = 0; j < count; j++) {
        const float16_t *p = (const float16_t *)x + 16 * kept[j];
        float16x8_t a = vld1q_f16(p), b = vld1q_f16(p + 8);
        s0 = vaddq_f32(s0, exp4(vsubq_f32(vcvt_f32_f16(vget_low_f16(a)), shift)));
        s1 = vaddq_f32(s1, exp4(vsubq_f32(vcvt_high_f32_f16(a), shift)));
        s2 = vaddq_f32(s2, exp4(vsubq_f32(vcvt_f32_f16(vget_low_f16(b)), shift)));
        s3 = vaddq_f32(s3, exp4(vsubq_f32(vcvt_high_f32_f16(b), shift)));
    }
    float sum = vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
    for (int k = body; k < n; k++) sum += expf((float)x[k] - top);
    return top + logf(sum);
}
