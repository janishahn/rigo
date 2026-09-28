#pragma once

/// log(sum(exp(x))) over n fp16 values, in fp32 with NEON.
float lse_f16(const _Float16 *x, int n);
