// Internal to Surface.cpp. Input is the upright VGA image and the display
// aspect ratio. Calibration can supply a scale check and measured rim sizes.
// Nothing here receives eye readings, application content, or target metadata.

struct DisplayTracker {
  static constexpr int K = 3;
  double aspect;
  bool calibratedRim = false;

  // Approximate intrinsics from straight, orthogonal monitor edges on this rig.
  static constexpr double focal = 615, radial = -.03;
  static constexpr V center = {326, 229};
  // Top, bottom, left, right. Lengths are fractions of a display half-width.
  double rim[4] = {.022, .055, .024, .024};
  explicit DisplayTracker(double aspect) : aspect(aspect) {}
  V rectify(V p) const {
    V q = p - center;
    return p - q * (radial * q.n2() / (focal * focal));
  }
  // Rectified pixel coordinates. The normal points into the display.
  // low/high are observed spans along the major axis, relative to center.
  struct Line {
    V n;
    double c, score, low, high, spread;
    double distance(V p) const { return n.dot(p) + c; }
    double length() const { return high - low; }
  };
  Line lines[4][K]{};
  struct Peak {
    double a, b, q;
  };
  vector<Peak> peaks;
  template <int stride>
  void scan(Gray im, int side) {
    peaks.clear();
    constexpr int length = stride == 1 ? W : H, span = stride == 1 ? H : W;
    int sign = side % 2 ? -1 : 1;
    for (int j = 3; j < span; j += 6) {
      const auto* row = im.a + (stride == 1 ? W * j : j);
      const auto get = [&](int i) -> int { return row[i * stride]; };
      int last = -15;
      double weight = 0;
      for (int i = 3; i < length - 3; i += 2) {
        // Negative-going step into the physical frame. Suppress narrow
        // bright features in a dark document and require exterior support.
        int delta = (get(i - 3) - get(i + 3)) * sign;
        if (delta < 33) continue;
        int a = get(i - 3 * sign), b = get(i + 3 * sign);
        if (b > 164) continue;
        int outer = get(clamp(i - 14 * sign, 0, length - 1));
        int near = min(get(clamp(i - 5 * sign, 0, length - 1)),
                       get(clamp(i - 9 * sign, 0, length - 1)));
        if (outer < b + min(20, delta / 3) ||
            near < max(42, min(157, b + 12)) || a < 55)
          continue;
        double v = delta / (delta + 65.) * clamp((199. - b) / 125., .30, 1.) *
                   clamp((a + outer) / 235., .2, 1.);
        if (i - last < 10 && v <= weight) continue;
        if (i - last < 10) peaks.pop_back();
        last = i;
        weight = v;
        double sum = 0, shift = 0;
        for (int t = max(1, i - 6); t <= min(length - 1, i + 7); t++) {
          double grad = max(0, sign * (get(t - 1) - get(t)) - 2);
          sum += grad;
          shift += grad * (t - i);
        }
        const double b0 = i + shift / max(1., sum);
        V pos = stride == 1 ? V{b0, j + .5} : V{j + .5, b0};
        pos = rectify(pos) - center;
        peaks.push_back(stride == 1 ? Peak{pos.y, pos.x, v}
                                    : Peak{pos.x, pos.y, v});
      }
    }
  }
  // Weighted Hough vote, then a robust line fit with a shrinking window.
  Line fit(int side) {
    if (peaks.size() < 6) return {};
    // Vote over slopes. Re-scoring near a peak gives subpixel position.
    double slope = 0, off = 0, best = 0;
    float hist[300];
    for (int i = -42; i <= 42; i++) {
      double s = i * .025;
      fill(hist, hist + 300, 0.f);
      for (auto p : peaks) {
        double k = (p.b - s * p.a) * .2 + 150;
        int l = int(k);
        if (l < 0 || l > 298) continue;
        hist[l] += p.q * (l + 1 - k);
        hist[l + 1] += p.q * (k - l);
      }
      for (int l = 1; l < 299; l++) {
        double score = hist[l] + .45 * (hist[l - 1] + hist[l + 1]);
        if (score > best) {
          best = score;
          slope = s;
          off = 5 * (l - 150);
        }
      }
    }
    if (best < 1.9) return {};
    double lo = 0, hi = 0, weight = 0, spread = 0;
    for (double t : {7., 4., 2.5, 2.}) {
      double a = 0, b = 0, aa = 0, ab = 0, w = 0;
      lo = 1e4;
      hi = -lo;
      weight = spread = 0;
      for (auto p : peaks) {
        double residual = p.b - (off + slope * p.a);
        if (abs(residual) > 2 * t) continue;
        double v = p.q / (1 + residual * residual / (t * t));
        a += p.a * v;
        b += p.b * v;
        aa += p.a * p.a * v;
        ab += p.a * p.b * v;
        w += v;
        if (abs(residual) < t * 1.5) {
          lo = min(lo, p.a);
          hi = max(hi, p.a);
          weight += v;
          spread += v * residual * residual;
        }
      }
      if (weight < 1.75 || hi - lo < 35 || aa * w - a * a < 1) return {};
      slope = (ab * w - a * b) / (aa * w - a * a);
      off = (b - slope * a) / w;
    }
    peaks.erase(
        remove_if(peaks.begin(), peaks.end(),
                  [&](Peak p) { return abs(p.b - off - slope * p.a) < 6; }),
        peaks.end());
    V normal = side < 2 ? V{-slope, 1.} : V{1., -slope};
    normal = normal.unit() * (side % 2 ? -1. : 1.);
    double c = -normal.dot(center) - off * (side < 2 ? normal.y : normal.x);
    return {normal, c, weight, lo, hi, sqrt(spread / weight)};
  }
  void detect(Gray im) {
    for (int i = 0; i < 4; i++) {
      if (i < 2)
        scan<W>(im, i);
      else
        scan<1>(im, i);
      for (int j = 0; j < K; j++) lines[i][j] = fit(i);
    }
  }
  // A rigid screen has six degrees of freedom. Solving for its two unit
  // axes and translation rules out many convincing but impossible trapezoids.
  struct Vec3 {
    double x, y, z;
    Vec3 operator+(Vec3 b) const { return {x + b.x, y + b.y, z + b.z}; }
    Vec3 operator-(Vec3 b) const { return {x - b.x, y - b.y, z - b.z}; }
    Vec3 operator*(double f) const { return {x * f, y * f, z * f}; }
    double dot(Vec3 b) const { return x * b.x + y * b.y + z * b.z; }
    Vec3 cross(Vec3 b) const {
      return {y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x};
    }
    double n2() const { return dot(*this); }
    Vec3 unit() const { return *this * (1 / sqrt(max(1.e-12, n2()))); }
    V xy() const { return {x, y}; }
  };
  struct Plane {
    Vec3 x = {1, 0, 0}, y = {0, 1, 0}, t = {0, 0, 2};
    Vec3 world(V a) const { return t + x * a.x + y * a.y; }
    Vec3 camera() const { return {t.dot(x), t.dot(y), t.dot(x.cross(y))}; }
    void rotate(Vec3 r) {
      x = (x + r.cross(x)).unit();
      y = (y + r.cross(y)).unit();
      y = (y - x * x.dot(y)).unit();
    }
    bool valid() const {
      if (!(t.z > .85 && t.z < 5.25 && x.x > .54 && y.y > .54 &&
            x.cross(y).z > .48))
        return false;
      Vec3 u = camera();
      return abs(u.x) < 1.65 && abs(u.y) < 1.5 && u.z > .77 && abs(t.x) < 1.7 &&
             abs(t.y) < 1.35;
    }
  };
  V view(Vec3 r) const { return center + r.xy() * (focal / r.z); }
  Vec3 normal(const Line& l) const {
    return {l.n.x, l.n.y, l.distance(center) / focal};
  }
  double offset(int i) const {
    return ((i & 1) ? 1 : -1) * ((i < 2 ? aspect : 1.) + rim[i]);
  }
  V along(int i, double s) const {
    return i < 2 ? V{s, offset(i)} : V{offset(i), s * aspect};
  }
  void pose(const Plane& p, Pose& m) const {
    double d = focal / p.t.z;
    V c = p.t.xy() * d;
    V a = p.x.xy() * d - c * (p.x.z / p.t.z),
      b = p.y.xy() * d - c * (p.y.z / p.t.z);
    m = {{center.x + c.x, center.y + c.y, a.x, a.y, b.x, b.y,
          rad * p.x.z / p.t.z, rad * p.y.z / p.t.z}};
    // Best fitting homography under weak radial distortion.
    if (radial != 0) {
      Eq eq;
      for (double s : {-.86, 0., .86})
        for (double t : {-.86, 0., .86}) {
          V q = {s, t * aspect}, v = m.project(q) - center;
          V e = v * (radial * v.n2() / (focal * focal));
          m.equation(eq, q, {1., 0.}, e.x, 1.);
          m.equation(eq, q, {0., 1.}, e.y, 1.);
        }
      eq.solve(m.p);
    }
  }
  // Each edge defines a plane through the camera. Opposite edges give
  // their common axis. Orthogonality fixes the other axis, then intersect
  // the three plane constraints for the screen center.
  bool triple(int h, int j, int k, int d, int l, Plane& p) const {
    Vec3 a = normal(lines[h][j]), b = normal(lines[h + 1][k]),
         c = normal(lines[d][l]);
    double det = c.dot(a.cross(b));
    if (abs(det) < .15) return false;
    Vec3 u = a.cross(b).unit(), v = u.cross(c).unit();
    p.x = h == 0 ? u : v;
    p.y = h == 0 ? v : u;
    if (p.x.x < 0) p.x = p.x * (-1);
    if (p.y.y < 0) p.y = p.y * (-1);
    u = h == 0 ? p.x : p.y;
    v = h == 0 ? p.y : p.x;
    p.t = (b.cross(c) * (-offset(h) * a.dot(v)) +
           c.cross(a) * (-offset(h + 1) * b.dot(v)) +
           a.cross(b) * (-offset(d) * c.dot(u))) *
          (1 / det);
    return p.valid();
  }
  struct Match {
    Plane p;
    int narrow = 0;
    double endpoint[2]{};
    const Line* sides[4]{};
    double score = -1e5;
    int count = 0;
  };
  // A persistent break in the outer silhouette (e.g. a camera clip) or
  // contrast on a thick lower lip can give a tangential measurement. Learn
  // their position only from well-supported poses, never from the UI.
  struct Detail {
    bool valid = false;
    V a{}, b{};
  };
  struct Memory {
    double center = 0, width = 0, count = 0;
    void add(double x, double w) {
      if (!(abs(x) < .84 && w > .025 && w < .26)) return;
      if (count > 5 && (abs(x - center) > .042 || abs(w - width) > .03)) return;
      count = min(90., count + 1.);
      center += (x - center) / count;
      width += (w - width) / count;
    }
  };
  Memory upperMemory, lowerMemory;
  Detail detail, lowerDetail;
  // The active area and the bezel can both produce a long edge. When the
  // physical frame was recently visible, prefer a strong line near it for
  // the detail search. Keep every candidate for the rigid plane fit.
  void preferRim(int side) {
    V p = view(previous.world(along(side, 0)));
    int best = 0;
    double score = 0;
    for (int j = 0; j < K; j++) {
      const auto& l = lines[side][j];
      double d = l.distance(p) / 80.;
      double q = strength(l) / (1 + d * d);
      if (q > score) {
        score = q;
        best = j;
      }
    }
    if (best) swap(lines[side][0], lines[side][best]);
  }
  // A backlit clip can appear nearly white. A bright mark on the lower
  // bezel can become gray when the page changes. Compare each possible
  // interval to the two neighboring strips in this exposure. Only the
  // top exterior and a thick bottom lip are eligible, never page content.
  Detail contrastDetail(Gray im, int side, bool tracked = false) const {
    const Line& l = lines[side][0];
    if (strength(l) < (tracked ? 5 : 10) || abs(l.n.y) < .76 ||
        (side && (rim[1] < .031 || rim[1] * focal / previous.t.z < 10)))
      return {};
    const auto& memory = side ? lowerMemory : upperMemory;
    auto point = [&](int x) {
      return V{x + .5, -(l.n.x * (x + .5) + l.c) / l.n.y};
    };
    double sum[W + 1]{}, square[W + 1]{};
    int valid[W + 1]{};
    for (int x = 0; x < W; x++) {
      V q = point(x), z = q - center;
      q = q + z * (radial * z.n2() / (focal * focal));
      int a = int(q.x), b = int(q.y);
      // The outer edge can be just outside the sensor while the mark
      // is visible. Sample only observed pixels above it.
      bool inside = a >= 0 && a < W && b >= 8 && b <= H + (tracked ? 4 : 0);
      double value = 0;
      if (inside) {
        auto p = im.a + a + min(H - 1, b - 3) * W;
        // A tracked lower mark must have material on both sides several
        // pixels inside the lip. A thin page line can end at the same edge.
        if (tracked)
          value = max({p[-2 * W], p[-3 * W], p[-4 * W]});
        else
          value = side ? max({p[0], p[-W], p[-2 * W], p[-3 * W], p[-4 * W]})
                       : 255. - (p[0] + p[-W] + p[-2 * W]) / 3.;
      }
      sum[x + 1] = sum[x] + value;
      square[x + 1] = square[x] + value * value;
      valid[x + 1] = valid[x] + inside;
    }
    Detail best;
    double score = 0;
    const int lo = side ? 6 : 11, hi = side ? 35 : 80;
    for (int x = 9; x < W - lo - 10; x++) {
      double left = (sum[x - 1] - sum[x - 9]) / 8;
      if (sum[x + 4] - sum[x] < 4 * (left + 30)) continue;
      for (int j = x + lo; j <= min(x + hi, W - 10); j++) {
        if (valid[j + 9] - valid[x - 9] != j + 18 - x) continue;
        double right = (sum[j + 9] - sum[j + 1]) / 8;
        if (abs(left - right) > 36 || sum[j] - sum[j - 4] < 4 * (right + 30))
          continue;
        double n = j - x, mean = (sum[j] - sum[x]) / n;
        double contrast = mean - max(left, right);
        if (contrast < 45 || mean < 75 ||
            (side && max(left, right) > (tracked ? 184 : 163)) ||
            (tracked && min(left, right) < 45))
          continue;
        double sd = sqrt(max(0., (square[j] - square[x]) / n - mean * mean));
        double outer =
            square[x - 1] - square[x - 9] + square[j + 9] - square[j + 1];
        double flank = sqrt(max(0., outer / 8 - left * left - right * right));
        if (sd > contrast * .65 || flank > 27) continue;
        V a = point(x), b = point(j - 1);
        if (memory.count >= 5) {
          double mid = unproject(previous, (a + b) * .5);
          double width = unproject(previous, b) - unproject(previous, a);
          if (abs(mid - memory.center) > .3 || abs(width - memory.width) > .045)
            continue;
        }
        double q = contrast - .55 * sd - .45 * flank + .24 * n;
        if (q > score) {
          score = q;
          best = {true, a, b};
        }
      }
    }
    return best;
  }
  // Detect a stable bright feature on an otherwise dark physical lower lip.
  // Require at least 11 pixels of estimated rim, sampling only pixels
  // 3 to 5 from its outside edge. Thin or unobserved lips need no feature.
  Detail lower(Gray im, const Line& l) const {
    if (strength(l) < 11 || l.n.y > -.65 || rim[1] < .031 ||
        rim[1] * focal / previous.t.z < 11)
      return {};
    int lo = 0, hi = 0;
    Detail best;
    double score = 0, above = 0, peak = 0;
    auto point = [&](int k) {
      return V{k + .5, -(l.n.x * (k + .5) + l.c) / l.n.y};
    };
    for (int k = 5; k < W - 5; k++) {
      V q = point(k), z = q - center;
      q = q + z * (radial * z.n2() / (focal * focal));
      int i = int(q.x), j = int(q.y);
      if (i < 0 || i >= W || j < 9 || j >= H + 2) {
        lo = 0;
        continue;
      }
      auto p = im.a + W * (j - 3) + i;
      int a = max({p[0], p[-W], p[-2 * W]});
      if (a > 152) {
        if (!lo) {
          lo = k;
          peak = 0;
          above = 0;
        }
        hi = k;
        peak = max(peak, double(a));
        above += max(a - 148, 0);
      } else if (lo && k - hi >= 5) {
        int span = hi - lo + 1;
        if (span >= 4 && span <= 34 && lo > 10 && above > score &&
            peak >= 171) {
          V a = point(lo), b = point(hi);
          V center = (a + b) * .5;
          if (lowerMemory.count < 5 ||
              abs(unproject(previous, center) - lowerMemory.center) < .26) {
            best = {true, a, b};
            score = above;
          }
        }
        lo = 0;
      }
    }
    return best;
  }
  Detail find(Gray im, const Line& l) const {
    if (strength(l) < 14 || l.n.y < .8) return {};
    // Match an irregularity breaking the outer contour. Its location is
    // estimated from several complete views. Use only exterior pixels.
    int begin = 0, end = 0, best = 0, bright = 0;
    Detail d;
    auto at = [&](int k) {
      return V{k + .5, -(l.n.x * (k + .5) + l.c) / l.n.y};
    };
    for (int k = 2; k < W - 2; k++) {
      V q = at(k), v = q - center;
      q = q + v * (radial * v.n2() / (focal * focal));
      int a = int(q.x), b = int(q.y);
      if (a < 0 || b < 8 || a >= W || b >= H) {
        begin = 0;
        bright = 0;
        continue;
      }
      auto t = im.a + b * W + a;
      if (max(t[-3 * W], t[-5 * W]) < 145) {
        if (begin == 0) begin = k;
        end = k;
      } else if (min(t[-3 * W], t[-5 * W]) > 150) {
        if (begin != 0 && k - end >= 2) {
          int n = end - begin + 1;
          if (n >= 10 && n < 99 && n > best && bright >= 7) {
            best = n;
            d = {true, at(begin), at(end)};
          }
          bright = begin = 0;
        }
        bright++;
      }
    }
    return d;
  }
  double unproject(const Plane& p, V q) const {
    Vec3 u = {q.x - center.x, q.y - center.y, focal}, f = p.x.cross(p.y);
    return (u * (p.t.dot(f) / u.dot(f)) - p.t).dot(p.x);
  }
  bool landmark(const Match& m, double& x, double& w, int side = 0) const {
    const auto& f = side ? lowerDetail : detail;
    if (!f.valid || m.sides[side] != &lines[side][0]) return false;
    x = unproject(m.p, (f.a + f.b) * .5);
    w = unproject(m.p, f.b) - unproject(m.p, f.a);
    return true;
  }
  bool familiar(const Match& m, int side) const {
    const auto& memory = side ? lowerMemory : upperMemory;
    double x, width;
    return memory.count >= 7 && landmark(m, x, width, side) &&
           abs(x - memory.center) <= .012 && abs(width - memory.width) <= .029;
  }
  static constexpr double detailWeight = .35;
  void constrain(const Match& m, Eq& eq, double s) const {
    for (int i : {0, 1}) {
      auto& memory = i ? lowerMemory : upperMemory;
      auto& f = i ? lowerDetail : detail;
      double x, w;
      if (memory.count < 5 || !landmark(m, x, w, i) ||
          abs(w - memory.width) > .034 || abs(x - memory.center) > .19)
        continue;
      V a = (f.a + f.b) * .5;
      V normal = lines[i][0].n.perp();
      Vec3 n = {normal.x, normal.y, normal.dot(center - a) / focal};
      Vec3 q = m.p.x * memory.center + m.p.y * offset(i);
      Vec3 r = q.cross(n);
      double g[8] = {n.x, n.y, n.z, r.x, r.y, r.z};
      eq.add(detailWeight * (m.count >= 3 ? .12 : 1.), g,
             -n.dot(m.p.t + q) / s);
    }
  }
  Plane previous;
  double last = -10, lastSupported = -10, lastPair = -10;
  static constexpr double prior = .035, partialSeconds = 4.;
  static constexpr double measuredDetailSeconds = 2.5;
  static constexpr double neck = .35;
  double strength(const Line& l) const {
    return min(l.score, l.length() * .117) / (1 + l.spread * l.spread * .32);
  }
  bool horizontalPair(const Line& top, const Line& bottom) const {
    // Keep the same strong primary edge required in the one-sided case.
    // The opposite rim can get much shorter as it leaves the image.
    double a = strength(top), b = strength(bottom);
    return calibratedRim && max(a, b) >= 18 && min(a, b) >= 6;
  }
  bool fullOutline() const {
    for (const auto& side : lines)
      if (strength(side[0]) < 10) return false;
    return true;
  }
  double separation(int i, const Line& l, V a, V b) const {
    double da = l.distance(a), db = l.distance(b);
    double x = i < 2 ? a.x - center.x : a.y - center.y;
    double y = i < 2 ? b.x - center.x : b.y - center.y;
    if (y - x < 5) return 1e6;
    double r = (db - da) / (y - x);
    double lo = l.low - x, hi = l.high - x;
    if (hi < 0 || lo > y - x ||
        min(hi, y - x) - max(lo, 0.) < min(.20 * (y - x), .45 * (hi - lo)))
      return 1e6;
    return abs(da + (lo + hi) * r * .5) +
           abs(r) * (.17 * (y - x) + .21 * l.length());
  }
  // Compare a fresh three-edge hypothesis with candidates from pairs
  // near the previous view. Penalize absent edges only inside the image.
  void compete(Plane p, Match& winner, double dt, bool fromTriple) const {
    double score = 0;
    if (!p.valid()) return;
    bool warm = dt < .21 && dt > 0;
    if (warm) {
      Vec3 c = p.camera() - previous.camera();
      double jump = (p.t - previous.t).n2();
      if (c.n2() > .06 || jump > .76) return;
      score -= min(105., 172 * sqrt(c.n2())) + min(38., 27 * sqrt(jump));
    }
    if (!warm) {
      Vec3 v = p.camera();
      if (hypot(v.x, v.y) > .75 * v.z) return;
    }
    Match m;
    m.p = p;
    for (int i = 0; i < 4; i++) {
      V a = view(p.world(along(i, -1))), b = view(p.world(along(i, 1)));
      double best = 0;
      for (auto& l : lines[i]) {
        if (!l.score) continue;
        double v = strength(l);
        if (v < l.length() * .016) continue;
        if (v < 3.05) continue;
        double e = separation(i, l, a, b);
        if (e > 9) continue;
        double s = (min(v, 37.) + min(v * 1.6, 12.)) / (1 + .035 * e * e);
        if (s > best) {
          m.sides[i] = &l;
          best = s;
        }
      }
      if (m.sides[i]) {
        m.count++;
        score += best;
      } else {
        int vis = 0;
        for (int k = 0; k < 6; k++) {
          V z = a + (b - a) * ((k + .5) / 6.);
          if (z.x > 9 && z.x < W - 10 && z.y > 9 && z.y < H - 10) vis++;
        }
        score -= vis * 3.2;
      }
    }
    int featureSide = m.sides[0] ? 0 : 1;
    if (!fromTriple && m.count == 1 && m.sides[featureSide]) {
      if (strength(*m.sides[featureSide]) < 18 || !familiar(m, featureSide))
        return;
      score += 12.;
    } else if (m.count < (fromTriple ? 3 : 2))
      return;
    double x, w;
    if (upperMemory.count >= 5 && landmark(m, x, w) &&
        abs(w - upperMemory.width) < .05)
      score += 15. / (1 + pow((x - upperMemory.center) / .025, 2));
    if (lowerMemory.count >= 5 && landmark(m, x, w, 1) &&
        abs(w - lowerMemory.width) < .04)
      score += 15. / (1 + pow((x - lowerMemory.center) / .02, 2));
    if (m.count == 3 && fromTriple) {
      int weak = 0;
      for (auto l : m.sides)
        if (l && strength(*l) < 13.) weak++;
      if (weak >= 2 && !warm) return;
      if (!warm)
        for (auto l : m.sides)
          if (l && (strength(*l) < 9 || strength(*l) < l->length() * .034))
            return;
    }
    if (m.count == 2) {
      if (!warm || (!m.sides[0] && !m.sides[1])) return;
      // Parallel edges alone allow arbitrary horizontal sliding. Require a
      // current feature agreeing with a landmark learned from full views.
      if (m.sides[0] && m.sides[1] &&
          (!horizontalPair(*m.sides[0], *m.sides[1]) ||
           !(familiar(m, 0) || familiar(m, 1))))
        return;
    }

    if (score < winner.score) return;
    m.score = score;
    winner = m;
  }
  // Linearize each point-to-plane constraint in a translation and a
  // small rotation. Partial views use a soft camera-position prior in
  // screen coordinates, allowing pan independently of physical translation.
  void optimize(Match& m, double reg, int it) {
    Plane& p = m.p;
    for (int t = 0; t < it; t++) {
      double s = p.t.z / focal;
      Eq eq;
      auto add = [&](V a, Vec3 n, double weight) {
        Vec3 q = p.x * a.x + p.y * a.y;
        Vec3 d = q.cross(n);
        double g[8] = {n.x, n.y, n.z, d.x, d.y, d.z};
        eq.add(weight, g, -n.dot(p.t + q) / s);
      };
      for (int i = 0; i < 4; i++)
        if (m.sides[i]) {
          auto& l = *m.sides[i];
          Vec3 n = normal(l);
          double w = clamp(strength(l) / 24., .14, 1.);
          for (double b : {-.65, .65}) add(along(i, b), n, w);
        }
      if (m.narrow)
        for (int i : {0, 1})
          if (m.endpoint[i] > 0)
            add(along(i, offset(m.narrow)),
                {0., 1., (center.y - m.endpoint[i]) / focal}, .4);
      constrain(m, eq, s);
      if (reg > 0) {
        // Soft prior on the camera's position in display coordinates.
        Vec3 z = {0, 0, neck}, c = p.t + z, u = previous.t + z;
        Vec3 a =
            u - previous.x * u.dot(previous.x) - previous.y * u.dot(previous.y);
        Vec3 dst = p.x * previous.x.dot(u) + p.y * previous.y.dot(u) +
                   p.x.cross(p.y) * sqrt(a.n2());
        Vec3 diff = (dst - c) * (1 / s);
        double dx[8] = {1, 0, 0, 0, -c.z, c.y};
        double dy[8] = {0, 1, 0, c.z, 0, -c.x};
        double dz[8] = {0, 0, 1, -c.y, c.x, 0};
        eq.add(reg, dx, diff.x);
        eq.add(reg, dy, diff.y);
        eq.add(reg, dz, diff.z);
        Vec3 r = (p.x.cross(previous.x) + p.y.cross(previous.y) +
                  p.x.cross(p.y).cross(previous.x.cross(previous.y))) *
                 (.5 / s);
        double b = reg * .038;
        for (int k = 3; k < 6; k++) {
          eq.a[k][k] += b;
          eq.a[k][8] += b * (k == 3 ? r.x : (k == 4 ? r.y : r.z));
        }
      }
      for (int i = 0; i < 8; i++) eq.a[i][i] += 1.e-7;
      double d[8] = {};
      eq.solve(d);
      p.t = p.t + Vec3{d[0], d[1], d[2]} * s;
      p.rotate(Vec3{d[3], d[4], d[5]} * s);
    }
  }
  // Reject a different-sized rectangle at reacquisition, while still
  // allowing a substantial change in distance after calibration.
  static bool compatible(const Pose& out, const Pose& seed) {
    // Ratio of physical axis length to distance from the camera.
    // Undo perspective foreshortening before comparing a large head pan.
    auto angularSize = [](const Pose& m, int axis) {
      V ray = m.center() - center;
      double g = m.p[6 + axis] / rad;
      V v = (axis ? m.yAxis() : m.xAxis()) + ray * g;
      return sqrt((v.n2() + focal * focal * g * g) / (ray.n2() + focal * focal));
    };
    double scale = angularSize(out, 0) / angularSize(seed, 0);
    double height = angularSize(out, 1) / angularSize(seed, 1);
    return scale > .58 && scale < 1.72 && height > .58 && height < 1.72;
  }
  // When the monitor leaves the frame, its horizontal edges can be too
  // short to win a global line vote. Measure a corner near the observed
  // end of a strong vertical edge, using the pose only for search direction.
  double corner(Gray im, const Plane& p, int j, const Line& l, int i) const {
    double y = center.y + (i == 0 ? l.low - 3 : l.high + 3);
    V end = {-(l.c + y * l.n.y) / l.n.x, y};
    if (y < 6 || y > H - 6 || end.x < 2 || end.x > W - 2) return 0;
    V a = view(p.world(along(i, offset(j))));
    if ((a - end).norm() > 40) return 0;
    V alongEdge = (view(p.world(along(i, 0))) - a).unit();
    V n = alongEdge.perp();
    if (n.y * (i ? -1 : 1) < 0) n = n * (-1);
    auto sample = [&](V p) {
      V d = p - center;
      return im.at(p + d * (radial * d.n2() / (focal * focal)));
    };
    double best = 0, found = 0;
    for (int dy = -6; dy <= 6; dy++) {
      double total = -8 * abs(dy);
      int support = 0;
      for (int k = 6; k <= 44; k += 3) {
        V q = end + alongEdge * k + n * dy;
        double dark = sample(q + n * 4), outside = sample(q - n * 4);
        if (dark < 0 || dark > 135 || outside - dark < 46 ||
            min(outside, sample(q - n * 7)) < 110)
          continue;
        total += min(150., outside - dark);
        support++;
      }
      if (total > best && support >= 5) {
        best = total;
        found = y + n.y * dy;
      }
    }
    return found;
  }
  bool cropped(Gray im, Match& out, bool warm) {
    for (int j : {2, 3}) {
      auto& side = lines[j][0];
      if (strength(side) < 18 || side.length() < 190 || abs(side.n.x) < .75)
        continue;
      double x = center.x - side.distance(center) / side.n.x;
      if ((j == 2 ? W - x : x) > W * .6) continue;
      Match m;
      m.p = previous;
      m.sides[j] = &side;
      optimize(m, prior, 3);
      if (!m.p.valid() || (m.p.camera() - previous.camera()).n2() > .06 ||
          (m.p.t - previous.t).n2() > .22) continue;
      for (int i : {0, 1}) m.endpoint[i] = corner(im, m.p, j, side, i);
      if (!m.endpoint[0] && !m.endpoint[1]) continue;
      if (!warm && (!m.endpoint[0] || !m.endpoint[1])) continue;
      m.narrow = j;
      m.count = 2;
      out = m;
      return true;
    }
    return false;
  }
  // Track the apparent thickness of a physical lower lip from full views.
  // Coordinates run inward from the outer silhouette. Require two distinct
  // drops in luminance over a substantial span, clear of the mark itself.
  double lipWidth = 0, lipViews = 0;
  double measureLip(Gray im, const Plane& p) const {
    auto& l = lines[1][0];
    if (!lowerDetail.valid || strength(l) < 12 || abs(l.n.y) < .8) return 0;
    V mid = (lowerDetail.a + lowerDetail.b) * .5;
    double profile[42]{};
    int n = 0;
    for (int x = -200; x <= 200; x += 6) {
      if (abs(x) < 20) continue;
      V a = mid + l.n.perp() * x;
      if (a.x < 32 || a.x > W - 32 || a.y < 48 || a.y > H - 6) continue;
      n++;
      for (int k = 0; k < 42; k++) {
        V q = a + l.n * (k - 6), z = q - center;
        profile[k] += im.at(q + z * (radial * z.n2() / (focal * focal)));
      }
    }
    if (n < 20) return 0;
    auto peak = [&](int first, int last) {
      auto edge = [&](int k) { return profile[k - 1] - profile[k + 1]; };
      int best = first + 6;
      for (int k = best + 1; k <= last + 6; k++)
        if (edge(k) > edge(best)) best = k;
      double v = edge(best), a = edge(best - 1), b = edge(best + 1);
      if (v < 22 * n) return -10.;
      return best - 6 + .5 * (b - a) / max(1., 2 * v - a - b);
    };
    double outer = peak(-3, 3), inner = peak(9, 32);
    if (outer < -4 || inner - outer < 9) return 0;
    V q = {lowerMemory.center, offset(1)};
    V span = view(p.world(q)) - view(p.world(q + V{0, -.05}));
    return (inner - outer) * .05 / max(1., abs(l.n.dot(span)));
  }
  void learnLip(Gray im, const Match& m) {
    if (!calibratedRim || lowerMemory.count < 7 || m.sides[1] != &lines[1][0])
      return;
    double w = measureLip(im, m.p);
    if (w < .03 || w > .075 || (lipViews > 5 && abs(w - lipWidth) > .006))
      return;
    lipViews = min(90., lipViews + 1.);
    lipWidth += (w - lipWidth) / lipViews;
  }
  // The inner and outer bezel can win opposite line votes. When all other
  // trackers miss, retry alternate observed lines against the last good
  // pose. Only the separate lower-mark search sees this measurement.
  int recover(Gray im, double time, Pose& out) {
    if (!calibratedRim || time <= last || time - last >= 1.4 ||
        time - lastSupported >= partialSeconds ||
        (upperMemory.count < 7 && lowerMemory.count < 7))
      return 0;
    // Keep a private fit on the stack. Do not copy any Hough peak storage.
    DisplayTracker trial(aspect);
    trial.previous = previous;
    trial.upperMemory = upperMemory;
    trial.lowerMemory = lowerMemory;
    copy_n(rim, 4, trial.rim);
    for (int count : {2, 1})
      for (int a = 0; a < (count == 2 ? K : 1); a++)
        for (auto& lower : lines[1]) {
          auto& upper = lines[0][a];
          if (count == 2) {
            if (!horizontalPair(upper, lower) ||
                upper.distance(center) + lower.distance(center) < 200)
              continue;
          } else if (time - lastPair >= measuredDetailSeconds ||
                     lipViews < 7 || strength(lower) < 12)
            continue;
          trial.lines[0][0] = upper;
          trial.lines[1][0] = lower;
          trial.detail = count == 2 ? trial.contrastDetail(im, 0) : Detail{};
          trial.lowerDetail = trial.contrastDetail(im, 1);
          if (!trial.detail.valid && !trial.lowerDetail.valid) continue;
          Match m;
          m.p = previous;
          if (count == 2) m.sides[0] = &trial.lines[0][0];
          m.sides[1] = &trial.lines[1][0];
          m.count = count;
          trial.optimize(m, prior, 4);
          if (!m.p.valid() || !(trial.familiar(m, 0) || trial.familiar(m, 1)) ||
              (m.p.camera() - previous.camera()).n2() > .24 ||
              (m.p.t - previous.t).n2() > .35)
            continue;
          // With a single edge, use the measured lip width to set the
          // distance while keeping the observed mark on its camera ray.
          if (count == 1) {
            double w = trial.measureLip(im, m.p);
            if (w < .8 * lipWidth || w > 1.25 * lipWidth) continue;
            Vec3 ray = m.p.world({lowerMemory.center, offset(1)});
            m.p.t = m.p.t + ray * (lipWidth / w - 1);
            if (!m.p.valid() || !trial.familiar(m, 1)) continue;
          }
          auto agrees = [&](int i) {
            return separation(i, *m.sides[i], view(m.p.world(along(i, -1))),
                              view(m.p.world(along(i, 1)))) <= 6;
          };
          if (!agrees(1) || (count == 2 && !agrees(0))) continue;
          pose(m.p, out);
          if (out.valid(aspect)) {
            rememberLower(m.p, time);
            return count;
          }
        }
    return 0;
  }
  // During a close lean the ordinary solver can run out of corners
  // while a calibrated lower mark and lip are still clearly visible.
  // Keep these measurements separate. This path never trains a mark,
  // changes the main pose or extends a timeout in the ordinary solver.
  struct LowerTrack {
    Plane plane;
    Memory mark;
    double lip = 0, time = -10, scaleTime = -10;
  } lowerTrack;
  void rememberLower(const Plane& p, double time) {
    if (!calibratedRim || lowerMemory.count < 7 || lipViews < 7) return;
    lowerTrack = {p, lowerMemory, lipWidth, time, time};
  }
  int followLower(Gray im, double time, Pose& out) {
    auto& priorFit = lowerTrack;
    double dt = time - priorFit.time;
    if (!calibratedRim || priorFit.lip <= 0 || dt <= 0 || dt >= .2)
      return 0;
    DisplayTracker trial(aspect);
    trial.previous = priorFit.plane;
    trial.upperMemory = upperMemory;
    trial.lowerMemory = priorFit.mark;
    copy_n(rim, 4, trial.rim);
    Detail marks[K];
    for (int j = 0; j < K; ++j) {
      const Line& l = lines[1][j];
      if (strength(l) < 5 || l.length() < W * .3) continue;
      trial.lines[1][0] = l;
      marks[j] = trial.contrastDetail(im, 1, true);
    }
    // Opposite edges give height. A side and mark constrain scale when
    // the top disappears. A single edge needs a recent width measurement.
    for (int other : {0, 2, 3, -1})
      for (int j = 0; j < K; ++j) {
        if (!marks[j].valid) continue;
        auto& bottom = trial.lines[1][0];
        bottom = lines[1][j];
        trial.lowerDetail = marks[j];
        V mid = (marks[j].a + marks[j].b) * .5;
        if (abs(unproject(priorFit.plane, mid) - priorFit.mark.center) > .105)
          continue;
        for (int k = 0; k < (other < 0 ? 1 : K); ++k) {
          Match m;
          m.p = priorFit.plane;
          m.sides[1] = &bottom;
          m.count = 1;
          trial.detail = {};
          bool measured = other >= 0;
          if (measured) {
            auto& l = trial.lines[other][0];
            l = lines[other][k];
            if (other == 0) {
              if (strength(l) < 2.5 || l.length() < W * .12 ||
                  l.distance(center) + bottom.distance(center) < 220)
                continue;
              trial.detail = trial.contrastDetail(im, 0);
            } else if (strength(l) < 12 || l.length() < 150)
              continue;
            m.sides[other] = &l;
            ++m.count;
          }
          trial.optimize(m, measured ? .008 : prior, 5);
          if (!m.p.valid() || !trial.familiar(m, 1)) continue;
          double w = trial.measureLip(im, m.p);
          if (w > 0 && (w < .82 * priorFit.lip || w > 1.22 * priorFit.lip))
            continue;
          if (!measured) {
            if (w > 0) {
              Vec3 ray = m.p.world({priorFit.mark.center, offset(1)});
              m.p.t = m.p.t + ray * (priorFit.lip / w - 1);
              if (!m.p.valid()) continue;
              measured = true;
            } else if (time - priorFit.scaleTime > .18 || dt > .13 ||
                       strength(bottom) < 20)
              continue;
          }
          double x, width;
          if (!trial.landmark(m, x, width, 1) || abs(x - priorFit.mark.center) > .012 ||
              abs(width - priorFit.mark.width) > (measured ? .016 : .009) ||
              (m.p.camera() - priorFit.plane.camera()).n2() > .12 ||
              (m.p.t - priorFit.plane.t).n2() > .22)
            continue;
          auto agrees = [&](int i) {
            return separation(i, *m.sides[i], view(m.p.world(along(i, -1))),
                              view(m.p.world(along(i, 1)))) <= 6;
          };
          if (!agrees(1) || (other >= 0 && !agrees(other))) continue;
          pose(m.p, out);
          if (!out.valid(aspect)) continue;
          priorFit.plane = m.p;
          priorFit.time = time;
          if (measured) priorFit.scaleTime = time;
          return m.count;
        }
      }
    return 0;
  }
  // A close setup may lose both ends of the top edge before we can learn
  // three sides. In this case a physical clip on the outside of the rim
  // supplies a second ray. Measure its location during the tag handoff.
  struct Clip {
    Plane seed;
    Memory memory;
    double opened = -1, frame = -1, seen = -1;
    V point{};
    bool enabled = false, calibrated = false;
  } clip, taggedClip;
  bool trackClip(double time, Pose& out, Clip& anchor) {
    if (!anchor.enabled || !isfinite(time) || time <= anchor.frame) return false;
    anchor.frame = time;
    if (anchor.opened < 0) anchor.opened = time;
    auto& l = lines[0][0];
    if (!detail.valid || strength(l) < 10 || l.length() < W * .42)
      return false;
    V mid = (detail.a + detail.b) * .5;
    double x = mid.x - center.x;
    if (x < l.low + 36 || x > l.high - 36) return false;

    const auto& seed = anchor.seed;
    auto& memory = anchor.memory;
    if (!anchor.calibrated && memory.count < 7) {
      if (time - anchor.opened > .50 ||
          separation(0, l, view(seed.world(along(0, -1))),
                     view(seed.world(along(0, 1)))) > 8)
        return false;
      double u = unproject(seed, mid);
      double w = unproject(seed, detail.b) - unproject(seed, detail.a);
      if (memory.count &&
          (abs(u - memory.center) > .022 || abs(w - memory.width) > .012))
        return false;
      memory.add(u, w);
      return false;
    }
    // A single edge does not constrain distance. Fit only the change in
    // viewing direction, using the clip ray and the plane of the top edge.
    // Reject translations that materially change the apparent clip width.
    Vec3 a0 = seed.world({memory.center, offset(0)}).unit();
    Vec3 b0 = a0.cross(seed.x).unit();
    Vec3 a = Vec3{mid.x - center.x, mid.y - center.y, focal}.unit();
    Vec3 b = normal(l).unit();
    auto turn = [&](Vec3 u) {
      return a * u.dot(a0) + b * u.dot(b0) + a.cross(b) * u.dot(a0.cross(b0));
    };
    Plane p{turn(seed.x), turn(seed.y), turn(seed.t)};
    if (!p.valid()) return false;
    double w = unproject(p, detail.b) - unproject(p, detail.a);
    double tolerance = anchor.calibrated ? .085 : .12;
    if (!(abs(w - memory.width) < tolerance * memory.width)) return false;
    // No propagation through a missing frame. Require two consistent
    // current observations to reacquire after a gap or a large jump.
    bool fresh = time - anchor.seen < .15 && (mid - anchor.point).norm() < 90;
    anchor.seen = time;
    anchor.point = mid;
    if (!fresh) return false;
    pose(p, out);
    if (!out.valid(aspect)) return false;
    if (!anchor.calibrated || clip.seen != time) {
      cornerTrack = {};
      for (int side : {2, 3})
        if (closeCorner(p, side, 26)) cornerTrack = {p, time, side, time};
    }
    return true;
  }
  // A pan can hide a previously visible clip before the lower corners
  // enter the image. For a short interval, follow the same bright corner
  // only while both its external and internal edges remain measurable.
  struct CornerTrack {
    Plane plane;
    double time = -10;
    int side = -1;
    double measured = -10;
  } cornerTrack;
  bool hasRimPair(int i) const {
    const auto& a = lines[i][0];
    const auto& b = lines[i ^ 1][0];
    if (strength(a) < 20 || strength(b) < 12 || a.n.dot(b.n) > -.995)
      return false;
    double w = a.distance(center) + b.distance(center);
    return w >= 3 && w <= 18;
  }
  bool closeCorner(const Plane& p, int side, double tolerance) const {
    const auto& top = lines[0][0];
    const auto& edge = lines[side][0];
    if (!hasRimPair(0) || !hasRimPair(side) ||
        edge.length() < H * .5 || top.length() < W * .45)
      return false;
    V pt = view(p.world({offset(side), offset(0)}));
    return abs(pt.x - center.x - (side == 2 ? top.low : top.high)) < tolerance &&
           abs(pt.y - center.y - edge.low) < tolerance;
  }
  bool followCorner(double time, Pose& out) {
    int side = cornerTrack.side;
    if (side < 0 || time <= cornerTrack.time || time - cornerTrack.time > .12 ||
        time < max(clip.frame, taggedClip.frame) || time - cornerTrack.measured > .65 ||
        !closeCorner(cornerTrack.plane, side, 38))
      return false;
    DisplayTracker trial(aspect);
    trial.previous = cornerTrack.plane;
    copy_n(rim, 4, trial.rim);
    Match m;
    m.p = trial.previous;
    m.sides[0] = &lines[0][0];
    m.sides[side] = &lines[side][0];
    m.count = 2;
    trial.optimize(m, prior, 4);
    if (!m.p.valid() || !closeCorner(m.p, side, 16) ||
        (m.p.camera() - trial.previous.camera()).n2() > .015 ||
        (m.p.t - trial.previous.t).n2() > .035)
      return false;
    for (int i : {0, side}) {
      if (separation(i, *m.sides[i], view(m.p.world(along(i, -1))),
                     view(m.p.world(along(i, 1)))) > 4)
        return false;
    }
    pose(m.p, out);
    if (!out.valid(aspect)) return false;
    cornerTrack.plane = m.p;
    cornerTrack.time = time;
    return true;
  }
  // A bright wall can wash out the sides of the clip. Measure the two
  // transitions, independently of the original thresholded footprint,
  // at several depths above the rim. Require bright material on both sides.
  Detail stemEdges(Gray im) const {
    const Line& l = lines[0][0];
    if (!detail.valid || strength(l) < 18 || l.length() < W * .6) return {};
    V tangent = (detail.b - detail.a).unit(), mid = (detail.a + detail.b) * .5;
    if (mid.x - center.x < l.low + 45 || mid.x - center.x > l.high - 45)
      return {};
    auto sample = [&](V q) {
      V v = q - center;
      return im.at(q + v * (radial * v.n2() / (focal * focal)));
    };
    auto edge = [&](V pt, V inward, double depth) {
      V q = pt - l.n * depth;
      auto get = [&](double x) { return sample(q + inward * x); };
      double white = min(get(-6), get(-8));
      double u = get(5), v = get(7), centerValue = sample(mid - l.n * depth);
      double black = max(u, v);
      if (white < 150 || min({u, v, centerValue}) < 0 ||
          black > white - 45 || centerValue > white - 35)
        return 100.;
      double level = .5 * (white + black);
      double prev = get(-5);
      for (int j = -4; j <= 4; ++j) {
        double z = get(j);
        if (prev >= level && z < level && z >= 0 && prev - z > 8)
          return j - 1 + (prev - level) / (prev - z);
        prev = z;
      }
      return 100.;
    };
    double a = 0, b = 0;
    int n = 0;
    for (int d = 3; d <= 7; ++d) {
      double x = edge(detail.a, tangent, d);
      double y = edge(detail.b, tangent * -1., d);
      if (abs(x) > 3 || abs(y) > 3) continue;
      if (n && (abs(x - a / n) > 1.5 || abs(y - b / n) > 1.5)) continue;
      a += x;
      b += y;
      ++n;
    }
    if (n < 3) return {};
    // Reject a narrow notch, an isolated page stroke or an obstruction
    // spanning the search area. Check material farther above the rim.
    V span = detail.b - detail.a;
    V above = mid - l.n * (.38 * span.norm());
    double wall = min(sample(above - span * 1.7), sample(above + span * 1.7));
    double left = sample(above - span * .19), right = sample(above + span * .19);
    if (wall < 140 || min(left, right) < 0 || max(left, right) > wall - 30)
      return {};
    return {true, detail.a + tangent * (a / n), detail.b - tangent * (b / n)};
  }
  struct StemTrack {
    double last = -1;
    int count = 0;
    V mid{};
  } stem;
  bool recoverStem(Gray im, double time, Pose& out) {
    auto& a = taggedClip;
    if (!a.enabled || !a.calibrated || !a.seed.valid() || time < a.frame ||
        time <= stem.last || view(a.seed.world({0, aspect})).y < H) return false;
    StemTrack before = stem;
    stem = {time, 0, {}};
    Detail fresh = stemEdges(im);
    if (!fresh.valid) return false;
    V mid = (fresh.a + fresh.b) * .5;
    if ((mid - (detail.a + detail.b) * .5).norm() > 1.6 ||
        (fresh.b - fresh.a).norm() < (detail.b - detail.a).norm() + .5 ||
        (mid - view(a.seed.world({a.memory.center, offset(0)}))).norm() > 78)
      return false;
    // Reuse the tagged turn and width checks on a private trial. Do not
    // refresh the primary clip or its corner timer on a recovery.
    DisplayTracker trial(aspect);
    copy_n(rim, 4, trial.rim);
    trial.lines[0][0] = lines[0][0];
    trial.detail = fresh;
    Clip check = a;
    check.frame = before.last;
    check.seen = before.count ? before.last : -1;
    check.point = before.mid;
    bool fits = trial.trackClip(time, out, check);
    if (!fits && check.seen != time) return false;
    stem.mid = mid;
    stem.count = time - before.last < .12 && (mid - before.mid).norm() < 7
        ? min(4, before.count + 1) : 1;
    return fits && stem.count >= 3;
  }
  // A dark room can hide the outside bezel. Locate the silhouette of
  // the same physical clip just inside the top of the bright panel.
  struct Intrusion {
    Memory memory;
    double opened = -1, seen = -1, center = 0, ratio = 0;
    bool enabled = false;
  } inner;
  void alignTop(Gray im, double time, Plane current, double* out) {
    if (!inner.enabled || time <= inner.seen) return;
    if (inner.opened < 0) inner.opened = time;
    auto& top = lines[1][0];
    if (strength(top) < 18 || top.length() < W / 2 || top.n.y > -.84) return;
    // The polarity here is opposite to the outer contour. Sample 1–3
    // pixels into the active area. Keep coordinates on the measured edge.
    DisplayTracker trial(aspect);
    auto& l = trial.lines[0][0];
    l = top;
    l.n = top.n * -1.;
    l.c = -top.c - 5.5 * l.n.y;
    Detail mark = trial.contrastDetail(im, 0);
    if (!mark.valid) return;
    mark.a.y -= 5.5;
    mark.b.y -= 5.5;
    V mid = (mark.a + mark.b) * .5;
    if (mid.x < 52 || mid.x > W - 52) return;
    auto& memory = inner.memory;
    if (memory.count < 7) {
      const auto& seed = clip.seed;
      if (time - inner.opened > .45 ||
          abs(top.distance(view(seed.world({0, -aspect})))) > 17)
        return;
      double x = unproject(seed, mid);
      double w = unproject(seed, mark.b) - unproject(seed, mark.a);
      if (memory.count &&
          (abs(x - memory.center) > .02 || abs(w - memory.width) > .008))
        return;
      memory.add(x, w);
      inner.seen = time;
      return;
    }
    current.t = current.t * 2;
    if (!current.valid() ||
        abs(top.distance(view(current.world({0, -aspect})))) > 4)
      return;
    double x = unproject(current, mid);
    double w = unproject(current, mark.b) - unproject(current, mark.a);
    double ratio = w / memory.width;
    if (!(ratio > .80 && ratio < 1.22 && abs(x - memory.center) < .19))
      return;
    bool steady = time - inner.seen < .13 &&
                  abs(x - inner.center) < .04 && abs(ratio - inner.ratio) < .06;
    inner.seen = time;
    inner.center = x;
    inner.ratio = ratio;
    // Require a material slide along the edge. A small apparent change
    // of scale on its own can come from exposure or a dark stroke.
    if (!steady || abs(x - memory.center) < memory.width / 3) return;
    // A foreground object can obscure the lower edge. Shrink an oversized
    // fit only when the observed clip is also narrower than expected.
    double scale = ratio < .94 ? ratio : 1.;
    double dx = .5 * (1 + x - scale * (1 + memory.center));
    double z = 1 + out[6] * dx;
    if (abs(z) < .25) return;
    for (int j : {0, 3, 6}) {
      if (j < 6) out[j + 2] = (out[j + 2] + out[j] * dx) / z;
      out[j] *= scale / z;
      out[j + 1] *= scale / z;
    }
  }
  int track(Gray im, Pose& out, double time, const Pose* seed) {
    if (time <= lowerTrack.time) lowerTrack = {};
    detect(im);
    double dt = time - last;
    bool warm = dt > 0 && dt < .2;
    const double detailSeconds = calibratedRim ? measuredDetailSeconds : .55;
    if (dt <= 0 || dt > 1.4) {
      // Discard the pose immediately on a break. Remember only the physical
      // feature dimensions through a brief look away on a calibrated setup.
      if (!calibratedRim || dt <= 0 || dt > 8) {
        upperMemory = {};
        lowerMemory = {};
        lipWidth = lipViews = 0;
      }
      previous = {};
      lastSupported = lastPair = -10;
    }
    Match best;
    if (calibratedRim) {
      if (warm) {
        preferRim(0);
        preferRim(1);
      }
      detail = contrastDetail(im, 0);
      lowerDetail = contrastDetail(im, 1);
    } else {
      detail = find(im, lines[0][0]);
      lowerDetail = lower(im, lines[1][0]);
    }

    for (int h : {0, 2})
      for (int j = 0; j < K; j++)
        if (strength(lines[h][j]) >= 3)
          for (int k = 0; k < K; k++)
            if (strength(lines[h + 1][k]) >= 3)
              for (int d : {2 - h, 3 - h})
                for (int l = 0; l < K; l++)
                  if (strength(lines[d][l]) >= 3) {
                    Plane p;
                    if (triple(h, j, k, d, l, p)) compete(p, best, dt, true);
                  }
    // An edge by itself never gives a pose. Briefly allow a single line
    // plus a learned detail after a supported pair, never on acquisition.
    if (warm && time - lastSupported < partialSeconds) {
      if ((detail.valid || lowerDetail.valid) &&
          horizontalPair(lines[0][0], lines[1][0])) {
        Match m;
        m.p = previous;
        m.sides[0] = &lines[0][0];
        m.sides[1] = &lines[1][0];
        m.count = 2;
        optimize(m, prior, 4);
        compete(m.p, best, dt, false);
      }
      if (time - lastPair < detailSeconds)
        for (int i : {0, 1})
          if (i ? (lowerMemory.count >= 7 && lowerDetail.valid)
                : (upperMemory.count >= 7 && detail.valid)) {
            Match m;
            m.p = previous;
            m.sides[i] = &lines[i][0];
            m.count = 1;
            optimize(m, .035, 4);
            compete(m.p, best, dt, false);
          }
      for (int i : {0, 1})
        for (int j : {2, 3})
          for (auto& a : lines[i])
            if (strength(a) > 3.55)
              for (auto& b : lines[j])
                if (strength(b) > 3.05) {
                  Match m;
                  m.p = previous;
                  m.sides[i] = &a;
                  m.sides[j] = &b;
                  m.count = 2;
                  optimize(m, .012, 3);
                  compete(m.p, best, dt, false);
                }
    }
    if (!best.count || best.score < (warm ? 14. : 92.)) {
      if (dt <= 0 || dt >= .4 || time - lastSupported >= partialSeconds ||
          !cropped(im, best, warm))
        return 0;
    }
    if (best.count == 1 && time - lastPair >= detailSeconds) return 0;
    optimize(best, warm || best.narrow ? prior : 0, 3);
    if (!best.p.valid()) return 0;
    pose(best.p, out);
    if (!out.valid(aspect)) return 0;
    if (!warm && seed && !compatible(out, *seed)) return 0;

    if (best.count >= 3 && best.score > 85) {
      double x, w;
      // A weak third edge can drift toward the clip predicted by the prior.
      // Do not train the landmark on that pose, or its error will accumulate.
      bool strong = true;
      for (auto edge : best.sides)
        if (edge && strength(*edge) < 18.) strong = false;
      if ((strong || best.count == 4) && landmark(best, x, w))
        upperMemory.add(x, w);
      if (landmark(best, x, w, 1)) lowerMemory.add(x, w);
      learnLip(im, best);
    }
    rememberLower(best.p, time);
    previous = best.p;
    last = time;
    if (best.count >= 2) lastPair = time;
    if (best.count >= 3)
      lastSupported = time;
    else if (best.count == 2 && upperMemory.count >= 5 && best.sides[0] &&
             detail.valid) {
      double x, w;
      if (landmark(best, x, w) && abs(x - upperMemory.center) < .035 &&
          abs(w - upperMemory.width) < .025)
        lastSupported = time;
    }
    return best.count;
  }
};
