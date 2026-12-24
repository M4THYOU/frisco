// Frisco only. The setup plane limits where we search. It is never a
// measurement.
struct FixedRows {
  bool enabled = false;
  Border border{};
  double h[8]{};
  void start(double aspect, const double* seed) {
    border.aspect = aspect;
    enabled = border.start(seed);
    copy_n(seed, 8, h);
  }
  V screen(double x, double y) const {
    V d = V{x, y} - T::center;
    V p = T::center + d * (1 - T::radial * d.n2() / (T::focal * T::focal));
    double u = p.x / W, v = p.y / H, a = h[0] - u * h[6], b = h[1] - u * h[7],
           c = u - h[2], e = h[3] - v * h[6], g = h[4] - v * h[7], k = v - h[5],
           det = a * g - b * e;
    if (abs(det) < 1e-7) return {-9, -9};
    return {(c * g - b * k) / det, (a * k - c * e) / det};
  }
  // Same asymmetric layout as gaze.gd. Reject text and ambiguous translations.
  struct Peak {
    V p;
    double value;
  };
  struct Fit {
    double shift = 0, scale = 0, height = 0, score = 0;
    int count = 0, sign = 0;
    bool both = false;
  } previous;
  double last = 0;
  bool applied = false;
  vector<float> smooth, tmp, response;

  template <int R, class Pixel>
  void blur(const Pixel* src, float* dst, double sigma) {
    float weights[R + 1];
    double sum = 0;
    for (int i = 0; i <= R; i++) {
      weights[i] = exp(-.5 * i * i / (sigma * sigma));
      sum += weights[i] * (i ? 2 : 1);
    }
    for (auto& w : weights) w /= sum;
    for (int y = 0; y < H; y++) {
      int start = y * W;
      for (int x = 0; x < W; x++) {
        int i = start + x;
        float v = weights[0] * src[i];
        for (int j = 1; j <= R; j++)
          v += weights[j] *
               (src[start + max(0, x - j)] + src[start + min(W - 1, x + j)]);
        tmp[i] = v;
      }
    }
    for (int y = 0; y < H; y++)
      for (int x = 0; x < W; x++) {
        int i = y * W + x;
        float v = weights[0] * tmp[i];
        for (int j = 1; j <= R; j++)
          v += weights[j] *
               (tmp[max(0, y - j) * W + x] + tmp[min(H - 1, y + j) * W + x]);
        dst[i] = v;
      }
  }

  void match(const vector<Peak>& peaks, int sign, vector<Fit>& fits) {
    if (peaks.size() < 3 || peaks.size() > 512) return;
    struct Delta {
      double x, dx, dy, strength;
      int row;
    };
    vector<Delta> choices;
    for (auto& peak : peaks) {
      V p = peak.p;
      if (peak.value >= 39 ||
          any_of(peaks.begin(), peaks.end(), [&](const Peak& q) {
            return &q != &peak && abs(p.x - q.p.x) < .04 &&
                   abs(p.y - q.p.y) < .024;
          }))
        continue;
      int row = p.y > .5;
      double dy = p.y - (row ? .976 : .024);
      if (abs(dy) >= .042) continue;
      for (double top : {.12, .30, .433, .531, .731, .88}) {
        double x = row ? 1 - top : top;
        if (abs(p.x - x) < .24)
          choices.push_back(
              {x - .5, p.x - x, dy, min(1., peak.value / 9), row});
      }
    }
    if (choices.size() > 200) return;
    for (auto a : choices)
      for (auto b : choices) {
        double span = b.x - a.x;
        if (span <= .2 || abs(a.dy - b.dy) >= .009) continue;
        Fit fit;
        fit.sign = sign;
        fit.scale = (b.dx - a.dx) / span;
        if (abs(fit.scale) >= .045) continue;
        fit.shift = a.dx - fit.scale * a.x;
        fit.height = (a.dy + b.dy) * .5;
        double strength = 0, lo[2] = {1, 1}, hi[2] = {-1, -1};
        int n[2] = {};
        for (auto d : choices) {
          double u = (d.dx - fit.shift - d.x * fit.scale) / .0037,
                 v = (d.dy - fit.height) / .0055;
          double error = u * u + v * v;
          if (error >= 1) continue;
          strength += d.strength;
          fit.score += 1 + .3 * d.strength - .45 * error;
          ++fit.count;
          ++n[d.row];
          lo[d.row] = min(lo[d.row], d.x);
          hi[d.row] = max(hi[d.row], d.x);
        }
        if (fit.count < 3 || strength < 2.1) continue;
        fit.both = n[0] >= 3 && n[1] >= 3 && hi[0] - lo[0] >= .3 &&
                   hi[1] - lo[1] >= .3;
        fit.score -= .5 * abs(fit.scale) / .06 + .2 * abs(fit.height) / .04;
        fits.push_back(fit);
      }
  }
  Fit findRows(const uint8_t* gray) {
    smooth.resize(W * H);
    tmp.resize(W * H);
    response.resize(W * H);
    blur<2>(gray, smooth.data(), .82);
    blur<5>(smooth.data(), response.data(), 2.1);
    for (int i = 0; i < W * H; i++) response[i] -= smooth[i];
    vector<Peak> peaks[2];
    for (int y = 5; y < H - 5; y++)
      for (int x = 5; x < W - 5; x++) {
        int i = y * W + x;
        double r = response[i];
        if (abs(r) < 3) continue;
        int sign = r > 0 ? 1 : -1;
        bool peak = true;
        for (int j = -2; j <= 2 && peak; j++)
          for (int k = -2; k <= 2; k++)
            if (sign * response[i + j * W + k] > abs(r)) {
              peak = false;
              break;
            }
        if (!peak) continue;
        V p = screen(x + .5, y + .5);
        if (abs(abs(p.y - .5) - .476) >= .047 || abs(p.x - .5) >= .72) continue;
        double mean = 0, square = 0;
        for (int off : {4, 3 + 3 * W, 4 * W, -3 + 3 * W, -4, -3 - 3 * W, -4 * W,
                        3 - 3 * W}) {
          double v = smooth[i + off];
          mean += v / 8;
          square += v * v / 8;
        }
        double level = (mean - smooth[i]) * sign,
               scatter = sqrt(max(0., square - mean * mean));
        double value = level - .82 * scatter;
        if (value < 3.6 || level >= 65 || scatter >= max(3.5, .6 * level))
          continue;
        auto refine = [&](int d) {
          double a = response[i - d] * sign, b = response[i + d] * sign;
          return .5 * (b - a) / max(.001, 2 * abs(r) - a - b);
        };
        peaks[sign > 0].push_back(
            {screen(x + .5 + refine(1), y + .5 + refine(W)), value});
      }
    vector<Fit> fits;
    match(peaks[0], -1, fits);
    match(peaks[1], 1, fits);
    Fit best;
    for (auto fit : fits)
      if (fit.score > best.score) best = fit;
    for (auto fit : fits)
      if (abs(fit.shift - best.shift) > .015 && fit.score > .82 * best.score)
        return {};
    return best;
  }

  int track(const uint8_t* gray, double time, int mode, double* out) {
    double plane[8];
    // Retry after a dark startup or a covered lens.
    if (border.checked >= 3 && border.accepted < 2) border.checked = border.accepted = 0;
    int sides = border.track(gray, plane);
    if (sides) copy_n(plane, 8, h);
    if (mode) copy_n(out, 8, h);
    Fit fit = findRows(gray), before = previous;
    double dt = time - last;
    previous = fit;
    last = time;
    bool measured = mode || sides;
    applied = fit.count && before.count && fit.sign == before.sign && dt > 0 &&
              dt < .12 && max(fit.count, before.count) >= 4 &&
              abs(fit.shift - before.shift) < .012 &&
              abs(fit.scale - before.scale) < .032 &&
              abs(fit.height - before.height) < .014 &&
              (measured || (fit.both && before.both));
    if (!applied) {
      if (mode || !sides) return mode;
      copy_n(h, 8, out);
      out[8] = sides * .25;
      return 5;
    }
    // Preserve measured edges. Only two well-spread rows can replace them.
    double scale = measured ? 0 : fit.scale, dx = fit.shift - .5 * scale,
           dy = measured ? 0 : fit.height;
    double z = 1 + h[6] * dx + h[7] * dy;
    if (abs(z) < .1) return mode;
    for (int j : {0, 3, 6}) {
      out[j] = h[j] * (1 + scale) / z;
      out[j + 1] = h[j + 1] / z;
      if (j < 6) out[j + 2] = (h[j + 2] + dx * h[j] + dy * h[j + 1]) / z;
    }
    out[8] = fit.count / 12.;
    return 5;
  }
};
