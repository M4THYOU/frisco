// Included inside Iris.cpp's private namespace. The LEDs can be much dimmer
// than reflections from a window or a glasses frame. Rank a compact peak by
// local contrast inside a dark iris. Saturate the peak contribution so a
// bright edge outside the iris cannot win on brightness alone.
bool dayReflection(const uint8_t* a, const int* sat, double* o) {
  double best = -1e6, contrast = 0;
  int x = 0, y = 0;
  for (int v = 22; v < H - 22; ++v) {
    for (int u = 22; u < W - 22; ++u) {
      if (a[v * W + u] < 85) continue;
      auto q = &sat[v * S + u];
      double hot = mean(q, 2), bg = mean(q, 8);
      if (hot - bg < 18) continue;
      double local = .55 * hot + .45 * mean(q, 1) - bg;
      double score = min(local, 64.) + .05 * local - 1.3 * mean(q, 22);
      if (score > best) {
        best = score;
        x = u;
        y = v;
        // Michelson contrast expressed on a byte scale.
        contrast = 255 * local / (local + 2 * bg);
      }
    }
  }
  if (x == 0) return false;
  // A local pedestal keeps a weak, diffuse glint measurable despite noise
  // in its peak pixel. Use no previous-frame or calibration information.
  auto q = &sat[y * S + x];
  double threshold = .32 * mean(q, 1) + .68 * mean(q, 8);
  double px = 0, py = 0, w = 0;
  for (int j = y - 7; j <= y + 7; ++j) {
    for (int i = x - 7; i <= x + 7; ++i) {
      double d = max(0., a[j * W + i] - threshold);
      w += d;
      px += d * i;
      py += d * j;
    }
  }
  if (w < 1) return false;
  o[0] = 2 * px / w + 1;
  o[1] = 2 * py / w + 1;
  o[2] = contrast;
  o[3] = w;
  o[4] = best;
  return true;
}

// In camera 1, bright sclera immediately to the right of the LED can pull
// the strongest peak off the iris. Look for the compact core on that same
// side only after both ordinary candidates fail. In half-resolution pixels
// the core tapers across four columns and six rows.
bool compactPrimary(const uint8_t* a, const int* sat, double* out) {
  int x0 = int(out[0] * .5), y0 = int(out[1] * .5);
  int x = 0, y = 0;
  double best = 0;
  for (int j = max(22, y0 - 12); j <= min(H - 23, y0 + 12); ++j) {
    for (int i = max(22, x0 - 25); i <= min(W - 23, x0 - 5); ++i) {
      auto q = &sat[j * S + i];
      if (a[j * W + i] < 155 || mean(q, 2) < 140) continue;
      double c = mean(q, 1);
      double dx = c - max(mean(q + 4, 1), mean(q - 4, 1));
      double dy = c - max(mean(q + 6 * S, 1), mean(q - 6 * S, 1));
      double score = min(2 * dx, dy);
      if (score > best) {
        best = score;
        x = i;
        y = j;
      }
    }
  }
  if (best < 40) return false;
  double threshold = mean(&sat[y * S + x], 1) - 25;
  double w = 0, px = 0, py = 0;
  for (int j = y - 3; j <= y + 3; ++j) {
    for (int i = x - 3; i <= x + 3; ++i) {
      double d = max(0., a[j * W + i] - threshold);
      px += d * i;
      py += d * j;
      w += d;
    }
  }
  if (w < 300) return false;
  double f[EB_EYE_COUNT] = {2 * px / w + 1, 2 * py / w + 1, best, w};
  iris(a, 0, f, f + 5);
  double r = max(f[7], f[8]);
  if (f[10] < 48 || f[11] > 1.5 || f[0] < f[5] || hypot(f[0] - f[5], f[1] - f[6]) >= .75 * r ||
      hypot(out[0] - f[5], out[1] - f[6]) < .80 * r)
    return false;
  copy_n(f, EB_EYE_COUNT, out);
  return true;
}

// The original detector's bright LED centroid is more stable in low light.
// Keep it unless it fails, or the reflection lies implausibly close to the
// iris rim. A weak reflection needs stronger rim evidence to reject eyelids.
bool adaptiveIris(const uint8_t* a, const int* sat, int eye, double* out, double* original) {
  auto radiusFraction = [](const double* o) {
    return hypot(o[0] - o[5], o[1] - o[6]) / max(o[7], o[8]);
  };
  const bool primary = reflection(a, sat, out);
  const bool fitted = primary && out[2] >= 40 && out[3] >= 300;
  bool usable = false;
  if (fitted) {
    iris(a, eye, out, out + 5);
    if (out[10] >= 37 && out[11] <= 2.5) {
      double r = radiusFraction(out);
      if (r < .80) return true;
      usable = r < .98;
    }
  }
  auto fallback = [&] {
    return usable || (eye == 0 && primary && out[2] < 40 && compactPrimary(a, sat, out));
  };
  double local[EB_EYE_COUNT];
  if (!dayReflection(a, sat, local) || local[2] < 40 || local[3] < 300) return fallback();
  iris(a, eye, local, local + 5);
  if (local[10] < 48 || local[11] > 2.5 || radiusFraction(local) >= .65) return fallback();

  // During a sideways glance the two LEDs can straddle the iris center.
  // If both horizontal peaks support an iris, switching LEDs would shift
  // the reference used at calibration. Keep the primary or abstain.
  if (primary && abs(out[1] - local[1]) < .20 * local[8]) {
    double u = out[0] - local[5], v = local[0] - local[5];
    if (u * v < 0 && min(abs(u), abs(v)) > .05 * local[7] && abs(u) < 1.5 * local[7]) {
      if (!fitted) iris(a, eye, out, out + 5);
      if (out[10] >= 37 && out[11] <= 2.5) return fallback();
    }
  }
  // A calibration that consistently saw the bright LED must keep using
  // that LED, even when a second candidate sits closer to the center.
  if (original && usable) copy_n(out, EB_EYE_COUNT, original);
  copy_n(local, EB_EYE_COUNT, out);
  out[4] = -1;
  return true;
}
