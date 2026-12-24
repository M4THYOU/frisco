// Calibrated partial outline fit shared with Handoff replay.
using T = DisplayTracker;
using Ray = T::Vec3;
constexpr double f = T::focal;

Ray ray(double u, double v, double z) {
  return {(u * W - T::center.x * z) / f, (v * H - T::center.y * z) / f, z};
}

struct Border {
  double aspect;
  T::Plane state;
  bool anchored = false;
  // Ratio of lateral displacement to distance, in the glasses camera frame.
  static constexpr double centralSlope = .12;
  static bool central(Ray t) { return abs(t.x) < centralSlope * t.z; }

  // Closest orthogonal frame to the two measured screen axes. Units are
  // display widths. Never use physical screen size or a known bezel.
  bool start(const double* h) {
    Ray a = ray(h[0], h[3], h[6]), b = ray(h[1], h[4], h[7]) * (1 / aspect);
    Ray c = ray(h[2], h[5], 1) + (a + b * aspect) * .5;
    Ray normal = a.cross(b).unit();
    state.x = (a + b.cross(normal)).unit();
    state.y = normal.cross(state.x);
    double scale = .5 * (a.dot(state.x) + b.dot(state.y));
    if (!(scale > 1e-5 && normal.z > .25)) return false;
    state.t = c * (1 / scale);
    return state.t.z > .28 && state.t.z < 3;
  }

  struct Sample {
    Ray r;
    int side;
  };
  Sample samples[2 * (W + H) / 8];
  int count = 0;
  void scan(const uint8_t* pixels, int side) {
    const bool horizontal = side < 2, reverse = side % 2;
    const int n = horizontal ? H : W, length = horizontal ? W : H;
    int run = 0;
    double last = 0;
    Ray pending[3];
    for (int j = 4; j < length; j += 8) {
      auto get = [&](int i) {
        i = clamp(i, 0, n - 1);
        if (reverse) i = n - 1 - i;
        return int(pixels[horizontal ? i * W + j : j * W + i]);
      };
      int i = 0;
      for (; i < n - 6; ++i) {
        int a = get(i), b = get(i + 6);
        // A dark text stroke can look like an edge on a bright document.
        // Require a wider exterior band in a centered view. An oblique view
        // can show a very thin strip beside the display.
#ifndef FIRST_FIT
        if (central(state.t) && (get(i - 5) >= 90 || get(i - 10) >= 90))
          continue;
#endif
        if (b > 55 && a < 110 && b - a > 31 && b > 1.45 * a) break;
      }
      if (i >= n - 6) {
        run = 0;
        continue;
      }
      double sum = 0, total = 0;
      for (int k = i; k < i + 8; ++k) {
        int g = max(0, get(k) - get(k - 1));
        sum += g;
        total += min(n - 1, k) * g;
      }
      double pos = total / max(1., sum);
      if (reverse) pos = n - pos;
      if (abs(pos - last) >= 6.4) run = 0;
      last = pos;
      V v = horizontal ? V{j + .5, pos} : V{pos, j + .5};
      V u = (v - T::center) * (1 / f);
      u = u * (1 - T::radial * u.n2());
      Ray r = {u.x, u.y, 1};
      // Isolated dots, small icons and short text strokes cannot start a line.
      if (run < 3) pending[run] = r;
      if (run == 3)
        for (auto p : pending) samples[count++] = {p, side};
      if (run >= 3) samples[count++] = {r, side};
      ++run;
    }
  }

  // A bright active area against a dark surround is a special case. Check
  // the interior using the calibrated plane before admitting it. A light
  // wall around a dark panel otherwise attracts the fit to the wrong side.
  bool bright(const uint8_t* pixels, const T::Plane& p) const {
    int total = 0, lit = 0;
    for (int j = -3; j <= 3; j++)
      for (int i = -5; i <= 5; i++) {
        Ray v = p.world({.085 * i, .13 * j * aspect});
        if (v.z <= 0) continue;
        V pt = T::center + v.xy() * (f / v.z);
        if (pt.x >= 0 && pt.x < W && pt.y >= 0 && pt.y < H) {
          ++total;
          lit += pixels[int(pt.y) * W + int(pt.x)] >= 80;
        }
      }
    return total >= 10 && lit * 2 > total;
  }
  int checked = 0, accepted = 0;

  int track(const uint8_t* pixels, double* out) {
#ifndef FIRST_FIT
    if (checked < 3) {
      accepted += bright(pixels, state);
      ++checked;
    }
    if (checked >= 3 && accepted < 2) return 0;
#endif
    count = 0;
    for (int k = 0; k < 4; ++k) scan(pixels, k);
    if (count < 20) return 0;
    int lengths[4] = {};
    for (int j = 0; j < count; j++) ++lengths[samples[j].side];
    auto q = state;
    double total[6] = {};
    int support = 0;
    for (int it = 0; it <= 4; ++it) {
      Ray z = q.x.cross(q.y);
      double plane = q.t.dot(z);
      if (!(plane > .12)) return 0;
      Ray lines[4];
      for (int k = 0; k < 4; k++) {
        Ray start = q.t + (k < 2 ? q.y * aspect : q.x) * ((k % 2 ? .5 : -.5));
        Ray l = start.cross(k < 2 ? q.x : q.y);
        lines[k] = l * (1 / max(1e-8, l.xy().norm()));
      }
      Eq eq;
      double density[4] = {};
      int hits[4] = {};
      int used = 0, close = 0;
      for (int k = 0; k < count; k++) {
        auto s = samples[k];
        Ray l = lines[s.side];
        double e = l.dot(s.r);
        // When an edge reappears, allow a wider search only if many
        // samples support both directions. Final agreement stays strict.
        bool wide = false;
#ifndef FIRST_FIT
        int other = s.side < 2 ? 2 : 0;
        wide = lengths[s.side] >= 20 && it < 2 &&
               lengths[other] + lengths[other + 1] >= 35;
#endif
        if (abs(e) * f >= (wide ? 200 : it == 0 ? 70 : 35)) continue;
        ++used;
        if (abs(e) * f < 5) {
          ++hits[s.side];
          ++close;
        }
        if (it == 4) continue;
        constexpr double spread[] = {25, 10, 4, 2.5};
        double u = e * f / spread[it], w = 1 / (1 + u * u);
        if (wide) w = max(w, .02);
        density[s.side] += w;
        Ray a = s.r.cross(l), b = l * (q.t.z * s.r.dot(z) / plane);
        double g[8] = {a.x, a.y, a.z, b.x, b.y, b.z};
        eq.add(w, g, e);
      }
      if (used < 8) return 0;
      if (it == 4) {
        for (int h : hits) support += h >= 9;
        if (!support || close < 20) return 0;
        break;
      }
      // Penalize the full step, not just the last solver iteration.
      double r = anchored ? 1 : .5;
      double prior[8] = {.12, .12, .16, r, r, r * .55, 1, 1};
      for (int a = 0; a < 8; a++) {
        eq.a[a][a] += prior[a];
        if (a < 6) eq.a[a][8] -= prior[a] * total[a];
      }
      // Parallel lines leave sliding along them poorly constrained. Keep the
      // projected center near its prior on acquisition. Use a softer
      // constraint when the screen fills the view from left to right.
      bool stabilize = !anchored;
#ifndef FIRST_FIT
      stabilize |= density[0] > 6 && density[1] > 6 && central(q.t);
#endif
      if (stabilize)
        for (int k = 0; k < 2; k++) {
          if (density[2 - 2 * k] + density[3 - 2 * k] > 5) continue;
          Ray b = k ? q.y : q.x, c = q.t * (1 / q.t.z);
          b = b * (1 / max(1e-8, b.xy().norm()));
          b.z = -b.xy().dot(c.xy());
          Ray a = c.cross(b);
          double g[8] = {a.x, a.y, a.z, b.x, b.y, b.z}, rhs = 0;
          for (int j = 0; j < 6; j++) rhs -= g[j] * total[j];
          eq.add(anchored ? 1 : 10, g, rhs);
        }
      double delta[8] = {};
      eq.solve(delta);
      for (int a = 0; a < 6; a++) total[a] += delta[a];
      Ray rot = {delta[0], delta[1], delta[2]};
      double angle = sqrt(rot.n2());
      if (angle > .4) return 0;
      auto turn = [&](Ray v) {
        if (angle < 1e-10) return v;
        Ray u = rot * (1 / angle);
        return v * cos(angle) + u.cross(v) * sin(angle) +
               u * ((1 - cos(angle)) * u.dot(v));
      };
      q.x = turn(q.x);
      q.y = turn(q.y);
      q.t = turn(q.t);
      q.t = q.t + Ray{delta[3], delta[4], delta[5]} * q.t.z;
      if (!(q.t.z > .28 && q.t.z < 3 && q.x.x > .3 && q.y.y > .3)) return 0;
    }
    Ray a = q.x, b = q.y * aspect, c = q.t - (a + b) * .5;
    if (c.z + min(0., a.z) + min(0., b.z) < .1) return 0;
    int j = 0;
    for (Ray u : {a, b, c}) {
      out[j] = (f * u.x + T::center.x * u.z) / (W * c.z);
      out[j + 3] = (f * u.y + T::center.y * u.z) / (H * c.z);
      if (j < 2) out[j + 6] = u.z / c.z;
      ++j;
    }
    state = q;
    anchored |= support >= 3;
#ifndef FIRST_FIT
    if (accepted < 2 || !bright(pixels, q)) return 0;
#endif
    return support;
  }
};
