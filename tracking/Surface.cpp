#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

#include "Vision.h"
using namespace std;
// Track the known board. The solver receives no gaze, target,
// timing labels, trial phase or fixation information. Every output must be
// constrained by pixels in the current image. The previous pose seeds a search.
namespace {
constexpr int W = 640, H = 480;
// Condition the depth derivatives to be comparable with translations.
constexpr double rad = 300;
struct V {
  double x, y;
  V operator+(V b) const { return {x + b.x, y + b.y}; }
  V operator-(V b) const { return {x - b.x, y - b.y}; }
  V operator*(double a) const { return {x * a, y * a}; }
  double dot(V a) const { return x * a.x + y * a.y; }
  double n2() const { return dot(*this); }
  double norm() const { return sqrt(n2()); }
  V unit() const { return *this * (1. / max(1e-8, norm())); }
  V perp() const { return {-y, x}; }
};
struct Gray {
  const uint8_t* a;
  double at(V q) const {
    q.x -= .5;
    q.y -= .5;
    if (!(q.x >= 0 && q.y >= 0 && q.x < W - 1 && q.y < H - 1)) return -1;
    int ix = (int)q.x, iy = (int)q.y;
    auto p = a + ix + W * iy;
    double u = q.x - ix, v = q.y - iy;
    return (p[0] + (p[1] - p[0]) * u) * (1 - v) +
           (p[W] + (p[W + 1] - p[W]) * u) * v;
  }
};
struct Eq {
  double a[8][9] = {};
  void add(double weight, const double* x, double rhs) {
    for (int i = 0; i < 8; i++) {
      double w = weight * x[i];
      for (int j = i; j < 8; j++) a[i][j] += w * x[j];
      a[i][8] += w * rhs;
    }
  }
  void solve(double* p) {
    for (int i = 0; i < 8; i++)
      for (int j = 0; j < i; j++) a[i][j] = a[j][i];
    for (int i = 0; i < 8; i++) {
      double b = a[i][i];
      if (b <= 1e-10) return;
      for (int j = i; j < 9; j++) a[i][j] /= b;
      for (int k = 0; k < 8; k++)
        if (k != i) {
          double c = a[k][i];
          for (int j = i; j < 9; j++) a[k][j] -= c * a[i][j];
        }
    }
    for (int i = 0; i < 8; i++) p[i] += a[i][8];
  }
};
struct Pose {
  // Image position, Jacobian and depth gradient at display center.
  double p[8] = {320, 240, 300, 0, 0, 300, 0, 0};
  V center() const { return {p[0], p[1]}; }
  V xAxis() const { return {p[2], p[3]}; }
  V yAxis() const { return {p[4], p[5]}; }
  double div(V q) const { return 1 + (q.x * p[6] + q.y * p[7]) / rad; }
  V project(V q) const {
    return center() + (xAxis() * q.x + yAxis() * q.y) * (1 / div(q));
  }
  V dx(V q) const {
    return (xAxis() - (project(q) - center()) * (p[6] / rad)) * (1 / div(q));
  }
  V dy(V q) const {
    return (yAxis() - (project(q) - center()) * (p[7] / rad)) * (1 / div(q));
  }
  void move(V d) {
    p[0] += d.x;
    p[1] += d.y;
  }
  void equation(Eq& eq, V q, V n, double residual, double weight) const {
    double d = div(q), a = q.x / d, b = q.y / d,
           u = -n.dot(project(q) - center()) / rad;
    const double z[8] = {n.x,     n.y,     n.x * a, n.y * a,
                         n.x * b, n.y * b, a * u,   b * u};
    eq.add(weight, z, residual);
  }
  void damp(Eq& s, const Pose& a, double shift, double scale, double plane,
            double shear) const {
    double d[8] = {shift, shift, scale, scale, scale, scale, plane, plane};
    for (int i = 0; i < 8; i++) {
      s.a[i][i] += d[i];
      s.a[i][8] += d[i] * (a.p[i] - p[i]);
    }
    // The two tangents have equal physical length and are orthogonal before
    // projection.
    V r = center() - V{320., 230.};
    // A weak shape prior, not an assertion of calibrated camera intrinsics.
    double f = 590., gx = p[6] / rad, gy = p[7] / rad;
    V u = xAxis() + r * gx, v = yAxis() + r * gy;
    double u2 = u.n2() + f * f * gx * gx, v2 = v.n2() + f * f * gy * gy;
    double n = sqrt(.5 * (u2 + v2));
    if (n < 10) return;
    double z = (u.dot(r) + f * f * gx) / rad, w = (v.dot(r) + f * f * gy) / rad;
    V a1 = u * gx - v * gy, a2 = u * gy + v * gx;
    double same[] = {a1.x, a1.y, u.x, u.y, -v.x, -v.y, z, -w};
    double orth[] = {a2.x, a2.y, v.x, v.y, u.x, u.y, w, z};
    s.add(shear / (n * n), same, (v2 - u2) * .5);
    s.add(shear / (n * n), orth, -u.dot(v) - f * f * gx * gy);
  }
  void pan(V t) {
    V c = center() - V{320, 230};
    double f = 590;
    V dir = (t - c * (t.dot(c) / (f * f + c.n2()))) * (1 / (f * f));
    for (int j = 2; j <= 4; j += 2) {
      V a = {p[j], p[j + 1]};
      double da = dir.dot(a);
      V u = a * (1. + dir.dot(c)) + c * da;
      p[j] = u.x;
      p[j + 1] = u.y;
      p[6 + (j - 2) / 2] -= rad * da;
    }
    move(t);
  }
  bool valid(double height = 0) const {
    for (double x : p)
      if (!isfinite(x)) return false;
    // A nearby screen can still overlap the camera even when its center
    // has moved far beyond the edge. Account for its projected half width.
    if (abs(p[0] - 320) > max(560., 320 + xAxis().norm()) ||
        abs(p[1] - 240) > 480 ||
        abs(p[6]) + abs(p[7]) * (height ? height : .65) > (height ? 180 : 145))
      return false;
    double a = xAxis().norm(), b = yAxis().norm();
    return a > 110 && a < 750 && b / a > .57 && b / a < 1.6 && p[2] > a * .35 &&
           p[5] > b * .35 && xAxis().perp().dot(yAxis()) > .72 * a * b;
  }
};
// The detector works on the original BGRA scene. Red minus blue gives
// two polarities, and relative green distinguishes the two hues in each.
// Accumulate weighted run centroids so small and blurred discs need no
// interior bit grid. Both the active rows and candidate list are bounded.
struct CornerTracker {
  double aspect, unit;
  V center[4]{};
  CornerTracker(double aspect, double unit) : aspect(aspect), unit(unit) {}
  bool light = false;
  double bezel = 0;
  V boundary(int edge, double r, double extra = 0) const {
    double sign = edge % 2 ? 1 : -1;
    return edge < 2 ? V{r, sign * (aspect + extra)}
                    : V{sign * (1 + extra), r * aspect};
  }

  struct Dot {
    V p;
    double strength;
    int id, peak;
    // A clipped patch or weak color cast may refine a known position. It
    // cannot establish a new screen on its own.
    bool seed() const {
      return peak >= 64 && p.x > 5 && p.x < W - 5 && p.y > 5 && p.y < H - 5;
    }
  };
  vector<Dot> dots;
  struct Blob {
    double x, y, mass, g;
    int left, right, first, last;
    int length, sign, peak;
  };
  void findDots(const uint8_t* base, int stride, int rotated) {
    constexpr int step = 4;
    dots.clear();
    Blob rows[96];
    int n = 0;
    for (int y = 0; y < H; y++) {
      const uint8_t* p = base + y * stride;
      for (int x = 0; x < W;) {
        const auto a = p + step * x;
        int red = a[1] - a[-1];
        if (abs(red) < 24) {
          x++;
          continue;
        }
        int sign = red > 0 ? 1 : -1;
        int left = x;
        while (x < W && (p[x * step + 1] - p[x * step - 1]) * sign >= 24) x++;
        int len = x - left;
        if (len > 54) continue;
        int j = 0;
        while (j < n && (rows[j].sign != sign || rows[j].right < left ||
                         rows[j].left > x || rows[j].last < y - 1))
          j++;
        if (j == n) {
          if (n == 96) continue;
          rows[n++] = {0, 0, 0, 0, left, x, y, y, 0, sign, 0};
        }
        auto& b = rows[j];
        b.last = y;
        b.left = min(b.left, left);
        b.right = max(b.right, x);
        b.length += len;
        for (int z = left; z < x; z++) {
          const auto c = p + z * step;
          int weight = (c[1] - c[-1]) * sign;
          b.peak = max(b.peak, weight);
          b.mass += weight;
          b.x += (z + .5) * weight;
          b.y += (y + .5) * weight;
          b.g += c[0] - min(c[1], c[-1]);
        }
      }
      for (int j = n - 1; j >= 0; j--) {
        if (y < H - 1 && rows[j].last == y) continue;
        Blob b = rows[j];
        rows[j] = rows[--n];
        int w = b.right - b.left, h = b.last - b.first + 1;
        if (b.length < 10 || b.length > 640 || h > 56 || w > 56 || h < 3 ||
            w < 3 || b.peak < 35)
          continue;
        double tone = b.g / b.mass;
        if (tone < -.42 || tone > 1.38) continue;
        V c = {b.x / b.mass, b.y / b.mass};
        if (rotated) c = V{W, H} - c;
        int id = (b.sign == -1 ? 1 : 0) + (tone > .53 ? 2 : 0);
        if (dots.size() < 180) dots.push_back({c, b.mass, id, b.peak});
      }
    }
  }
  // The integrated color difference scales with the projected disc area.
  // Learn the camera's response only after a multi-corner match. A clipped
  // disc can still give a position, but cannot constrain scale.
  double scale = 0;
  double gain[4] = {};
  void addArea(Eq& eq, const Pose& m, const Dot& d) const {
    double reference = gain[d.id] ? gain[d.id] : scale;
    if (reference < 25 || d.p.x < 12 || d.p.y < 12 || d.p.x > W - 12 ||
        d.p.y > H - 12)
      return;
    double z = .5 * log(density(m, d) / reference);
    V q = center[d.id], x = m.xAxis(), y = m.yAxis();
    // Derivative of log radius. Local area varies as det(J) / div(q)^3.
    double a = .5 / x.perp().dot(y), b = -1.5 / (m.div(q) * rad);
    double row[] = {0,        0,       a * y.y, -a * y.x,
                    -a * x.y, a * x.x, b * q.x, b * q.y};
    eq.add(18000. / (1 + z * z * 100), row, z);
  }
  double density(const Pose& m, const Dot& d) const {
    V q = center[d.id];
    constexpr double pi = 3.141592653589793;
    double size = m.dx(q).perp().dot(m.dy(q)) * pi * (4 * unit) * (4 * unit);
    return d.strength / max(1., size);
  }
  bool plausible(const Pose& m, const Dot& d) const {
    double v = density(m, d);
    if (!scale) return v > 43 && v < 610;
    double ratio = v / scale;
    return ratio > .45 && ratio < 2.35;
  }
  bool onMargin(Gray im, const Pose& m, const Dot& d) const {
    V q = center[d.id];
    V y = m.dy(q) * (q.y > 0 ? 1. : -1.), x = m.dx(q) * (q.x > 0 ? 1. : -1.);
    // A dot sits a known distance from each of two physical edges.
    double r = unit * 8;
    auto side = [&](V axis, double depth) {
      double pos = depth + (bezel);
      double contrast = -1000;
      for (int i = -3; i <= 3; i++) {
        V t = d.p + axis * (pos + i * r * .16);
        double a = im.at(t - axis * (r * .44)), b = im.at(t + axis * (r * .44));
        if (min(a, b) < 0) continue;
        contrast = max(contrast, light ? a - b : b - a);
      }
      return contrast == -1000 || contrast >= 6;
    };
    return side(x, 1 - abs(q.x)) && side(y, aspect - abs(q.y));
  }
  double borderScore(Gray im, const Pose& m) const {
    double total = 0;
    for (int e = 0; e < 4; e++) {
      int seen = 0;
      double sum = 0;
      for (int j = -4; j <= 4; j++) {
        V q = boundary(e, j / 5.);
        V p = m.project(q);
        V v = (e < 2 ? m.dy(q) : m.dx(q)) * (e % 2 ? -1. : 1.);
        double a = im.at(p + v * .052), b = im.at(p - v * .068);
        if (min(a, b) < 0) continue;
        seen++;
        double diff = a - b;
        // A dark screen and the wall beyond the bezel often have much
        // less contrast than a bright document against the same wall.
        sum += clamp(diff / (diff < 0 ? 35. : 70.), -1., 1.);
      }
      total += sum / max(5, seen);
    }
    return total;
  }
  // Bootstrap a similarity transform from pairs of different hues. Require
  // independent evidence from the screen boundary or the other corners.
  bool acquire(Gray im, Pose& m) {
    bool quartet = false;
    double best = 0;
    for (auto& a : dots)
      for (auto& b : dots) {
        if (a.id >= b.id || !a.seed() || !b.seed()) continue;
        V d = b.p - a.p;
        if (d.norm() < 90) continue;
        int i = a.id, j = b.id;
        V q = center[j] - center[i];
        V x = {d.dot(q) / q.n2(), d.dot(q.perp()) / q.n2()};
        if (x.x < 140 || x.x > 480 || abs(x.y) > x.x * .72) continue;
        V y = x.perp();
        V origin = a.p - x * center[i].x - y * center[i].y;
        if (abs(origin.x - 320) > 360 || abs(origin.y - 240) > 250) continue;
        Pose guess{{origin.x, origin.y, x.x, x.y, y.x, y.y, 0, 0}};
        if (!plausible(guess, a) || !plausible(guess, b)) continue;
        int hits = 2;
        double score = 0;
        for (int k = 0; k < 4; k++) {
          V u = guess.project(center[k]);
          double err = 5000;
          for (auto& p : dots)
            if (p.id == k && plausible(guess, p))
              err = min(err, (u - p.p).n2());
          if (err < 1600 && k != i && k != j) hits++;
          score += 1. / (1 + err / 250.);
        }
        if (hits == 2) {
          // A clipped board normally exposes two neighbors. Two isolated
          // diagonal hues offer no common screen edge to check.
          if (abs(q.x) > 1 && abs(q.y) > aspect) continue;
          if (dots.size() > 8 && best > 4.4) continue;
        }
        double w = borderScore(im, guess);
        double edge = abs(w);
        if ((hits == 2 && edge < (w > 0 ? 1.25 : 1.)) ||
            (hits == 3 && edge < (w > 0 ? .7 : .5)))
          continue;
        score += edge - (origin - V{320, 240}).n2() * .000004;
        if (score > best) {
          m = guess;
          best = score;
          light = w > 0;
          quartet = hits == 4;
        }
      }
    // Four independent hues can initialize even when edge contrast is
    // absent. The fit below rechecks all four after perspective refinement.
    return quartet || best > 2.7;
  }
  // A clipped display may expose just one or two dots. Find the strongest
  // coherent line along each predicted edge and refine it with a robust fit.
  // Reject busy regions rather than fitting the nearest document divider.
  struct Side {
    V origin, normal;
    double weight;
  };
  Side findSide(Gray im, const Pose& m, int e, const Pose& prev,
                bool fresh, bool display = false) const {
    V q = boundary(e, 0, bezel);
    V origin = m.project(q);
    V dir = (e < 2 ? m.dx(q) : m.dy(q)).unit();
    V inward = dir.perp() * (e == 0 || e == 3 ? 1. : -1.);
    struct Peak {
      double t, d, w;
    };
    Peak peaks[41 * 3];
    int n = 0, seen = 0;
    // With no previous pose the opposite edge of a dim display may
    // project far from the initial guess. Widen only the initial search
    // and insist on a coherent line over a larger share of the samples.
    const bool wide = fresh && (!light || display);
    int range = fresh ? (wide ? 3 * 37 : 37) : 34;
    for (int j = -20; j <= 20; j++) {
      V pos = boundary(e, j / 21., bezel);
      V p = m.project(pos);
      if (p.x < -range || p.y < -range || p.x >= W + range || p.y >= H + range)
        continue;
      double t = (p - origin).dot(dir);
      int n0 = n;
      double motion = fresh ? 0 : abs(inward.dot(p - prev.project(pos)));
      double span = clamp(.33 * motion, wide ? 5. : 3.5, 14.);
      for (int d = -range; d <= range; d += 2) {
        V s = p + inward * d;
        double a = im.at(s + inward * span), b = im.at(s - inward * span);
        if (min(a, b) < 0) continue;
        double diff = light ? a - b : b - a;
        if (diff < (light ? 14 : 11) ||
            (light ? a < 112 || b > 145 : a > 107))
          continue;
        double inside = im.at(s + inward * (span + 10));
        if (inside >= 0 && (light ? inside < 103 : inside > 131)) continue;
        // In outline mode a narrow dark bezel can separate a bright UI
        // from a bright wall. Don't follow a dark line inside the document.
        if (display && !light) {
          double outside = im.at(s - inward * (span + 9));
          if (outside >= 0 && outside < a + 9) continue;
          double far = im.at(s - inward * (span + 28));
          if (far >= 0 && far < a + 9) continue;
        }
        if (display && light) {
          double inside2 = im.at(s + inward * (span + 28));
          if (inside2 >= 0 && inside2 < 85) continue;
        }
        double w = diff / (diff + 35.) / (1 + (wide ? .00008 : .001) * d * d);
        w *= clamp((light ? (a - 96) : (122 - a)) / 47., .03, 1.) * 1.43;
        if (n > n0 && d - peaks[n - 1].d < 7) {
          if (w > peaks[n - 1].w) peaks[n - 1] = {t, double(d), w};
        } else if (n < n0 + 3)
          peaks[n++] = {t, double(d), w};
        else {
          int low = n0;
          for (int z = n0 + 1; z < n; z++)
            if (peaks[z].w < peaks[low].w) low = z;
          if (w > peaks[low].w) peaks[low] = {t, double(d), w};
        }
      }
      seen++;
    }
    if (n < 5) return {};
    double best = 0, angle = 0, offset = 0;
    for (int i = 0; i < n; i += 2) {
      for (int j = i; j < n; j += 3) {
        double dt = peaks[j].t - peaks[i].t;
        if (i != j && abs(dt) < 52) continue;
        double slope = i == j ? 0 : (peaks[j].d - peaks[i].d) / dt;
        if (abs(slope) > (wide ? .5 : .26)) continue;
        double k = peaks[i].d - slope * peaks[i].t;
        double v = 0;
        for (int h = 0; h < n; h++) {
          auto r = peaks[h];
          double d = r.d - k - slope * r.t;
          if (abs(d) <= 4) v += r.w / (1 + .04 * d * d);
        }
        if (v > best) {
          best = v;
          angle = slope;
          offset = k;
        }
      }
    }
    double needed = wide ? .18 * max(14, seen) : .145 * seen;
    if (best < max(3.1, needed)) return {};
    for (int j = 0; j < 3; j++) {
      double s = 0, t = 0, d = 0, tt = 0, td = 0;
      for (int h = 0; h < n; h++) {
        auto r = peaks[h];
        double error = r.d - offset - angle * r.t;
        if (abs(error) > 5) continue;
        double w = r.w / (1 + .15 * error * error);
        s += w;
        t += w * r.t;
        d += w * r.d;
        tt += w * r.t * r.t;
        td += w * r.t * r.d;
      }
      if (s <= 2 || tt * s - t * t < .01) return {};
      angle = (td * s - t * d) / (tt * s - t * t);
      offset = (d - angle * t) / s;
    }
    return {origin + inward * offset, (inward - dir * angle).unit(),
            best / max(14, seen)};
  }

  // Reassociate each corner after each pose update. Never reuse an earlier
  // frame's matches. A full quartet can resolve even a low-contrast bezel.
  const Dot* nearest(Gray im, const Pose& m, int id, double radius,
                     bool requireEdge) const {
    V p = m.project(center[id]);
    const Dot* found = nullptr;
    double best = radius * radius;
    for (const auto& d : dots) {
      if (d.id != id) continue;
      double err = (d.p - p).n2();
      if (err > best || !plausible(m, d) ||
          (requireEdge && !onMargin(im, m, d)))
        continue;
      best = err;
      found = &d;
    }
    return found;
  }

  bool alignDots(Gray im, Pose& m, const Pose& prev, bool fresh, int& hits,
                 bool requireEdge = true) const {
    // Center both translation and scale on the best color matches.
    for (int iter = 0; iter < 4; iter++) {
      Eq eq;
      int n = 0;
      V correction = {};
      double sumSquared = 0;
      for (int j = 0; j < 4; j++) {
        const Dot* found = nearest(im, m, j, iter == 0 ? 65 : 35, requireEdge);
        if (!found) continue;
        V q = center[j], delta = found->p - m.project(q);
        double squared = delta.n2();
        double w = 7. / (1 + squared / 225.);
        n++;
        correction = correction + delta;
        sumSquared += squared;
        m.equation(eq, q, {1., 0.}, delta.x, w);
        m.equation(eq, q, {0., 1.}, delta.y, w);
      }
      if (n < 1) break;
      // Three points leave a projective ambiguity. If their motions agree
      // to within one pixel RMS, preserve perspective for the edge search
      // instead of bending the unseen fourth corner toward the shape prior.
      if (!fresh && iter == 0 && n == 3 && sumSquared - correction.n2() / n < n) {
        m.move(correction * (1. / n));
        break;
      }
      Pose moved = m;
      if (!fresh && n <= 2) moved.pan(correction * (1. / n));
      m.damp(eq, moved, .003, .08, .21, 1.35);
      eq.solve(m.p);
      if (!m.valid(aspect)) return false;
    }
    const bool wide = fresh && !light;
    Side side[4];
    double support = 0;
    for (int i = 0; i < 4; i++) {
      side[i] = findSide(im, m, i, prev, fresh);
      support += side[i].weight;
    }
    Pose anchor = m;
    // Jointly fit color centroids, perspective scale and the visible edges.
    for (int iter = 0; iter < (wide ? 7 : 5); iter++) {
      // Let distant edges correct the initial angle before downweighting
      // outliers to the same five-pixel tolerance as an ordinary frame.
      double variance = wide && iter < 3 ? 10000. : (iter == 0 ? 225. : 25.);
      Eq eq;
      for (int i = 0; i < 4; i++) {
        auto s = side[i];
        if (!s.weight) continue;
        for (int j = -8; j <= 8; j++) {
          V q = boundary(i, j / 9., bezel);
          V p = m.project(q);
          if (p.x < -60 || p.y < -60 || p.x >= W + 60 || p.y >= H + 60)
            continue;
          double err = s.normal.dot(s.origin - p);
          m.equation(eq, q, s.normal, err,
                     s.weight * (wide ? 3 : 1.) / (1 + err * err / variance));
        }
      }
      hits = 0;
      for (int j = 0; j < 4; j++) {
        const Dot* found = nearest(
            im, m, j, iter == 0 ? 40 : (iter <= 2 ? 22 : 12), requireEdge);
        if (!found) continue;
        V q = center[j], delta = found->p - m.project(q);
        double squared = delta.n2();
        double w = 90. / (1 + squared / 144.);
        hits++;
        addArea(eq, m, *found);
        m.equation(eq, q, {1., 0.}, delta.x, w);
        m.equation(eq, q, {0., 1.}, delta.y, w);
      }
      if (hits < 1) return false;
      m.damp(eq, anchor, .007, .023, .1, .8);
      eq.solve(m.p);
      if (!m.valid(aspect)) return false;
    }
    if (!requireEdge) return hits == 4;
    int expected = 0;
    for (int j = 0; j < 4; j++) {
      auto x = m.project(center[j]);
      if (x.x > 13 && x.x < W - 13 && x.y > 13 && x.y < H - 13) expected++;
    }
    if ((fresh && hits < 2) || hits < expected - 1) return false;
    if (wide && hits == 2) {
      // Accept a pair only on a clipped screen with independent evidence
      // for both axes. A second horizontal edge alone cannot verify yaw.
      if (expected > 2 || (!side[0].weight && !side[1].weight) ||
          (!side[2].weight && !side[3].weight))
        return false;
    }
    return hits >= 3 || (hits >= 2 && support > .05) ||
           (hits >= 1 && support > .22);
  }
  // On a dark display the strongest transition may be the outside edge of
  // the bezel. Estimate its offset from the dots on reacquisition.
  void measureBezel(Gray im, const Pose& m) {
    bezel = 0;
    if (!light) {
      double diffs[60];
      int n = 0;
      for (int e = 0; e < 4; e++) {
        for (int j = -7; j <= 7; j++) {
          V q = boundary(e, j / 8.);
          V v = (e < 2 ? m.dy(q) : m.dx(q)) * (e % 2 ? 1. : -1.);
          double s = 34, off = 0;
          for (int k = -10; k <= 15; k++) {
            V p = m.project(q) + v * (k * .003);
            double a = im.at(p - v * .007), b = im.at(p + v * .007);
            if (min(a, b) >= 0 && b - a > s) {
              s = b - a;
              off = k * .003;
            }
          }
          if (s > 34) diffs[n++] = off;
        }
      }
      if (n >= 8) {
        sort(diffs, diffs + n);
        bezel = clamp(diffs[n / 2], 0., .04);
      }
    }
  }

  // Codes give the active area during calibration. Measure the outer
  // frame independently on each side, in units of half the display width.
  // Positive offsets point outwards. Ignore clipped and ambiguous edges.
  double rim(Gray im, const Pose& m, int e) const {
    double samples[25];
    int n = 0;
    for (int j = -12; j <= 12; j++) {
      V q = boundary(e, j / 13.);
      V dir = (e < 2 ? m.dy(q) : m.dx(q)) * (e % 2 ? 1. : -1.);
      V p = m.project(q);
      double best = 22, offset = 0;
      for (int k = -2; k <= 20; k++) {
        V x = p + dir * (.004 * k);
        double a = im.at(x - dir * .007), b = im.at(x + dir * .007);
        if (a < 0 || a > 110 || b - a <= best) continue;
        double outside = im.at(x + dir * .025);
        if (outside < a + 14) continue;
        best = b - a;
        offset = .004 * k;
      }
      if (best > 22) samples[n++] = offset;
    }
    if (n < 6) return -1;
    sort(samples, samples + n);
    if (samples[3 * n / 4] - samples[n / 4] > .018) return -1;
    return max(0., samples[n / 2]);
  }

  // Fit the current outline without code, dot, or gaze observations.
  // A light workspace exposes the active edge, a dark one the outer frame.
  // Choose per side so a dark canvas and a light toolbar can coexist.
  int outline(Gray im, Pose& m, const Pose& prev, const Pose& initial, const double* rim,
              bool fresh) {
    // Interior graphics (including rectangular white panels on dark
    // screens) do not tell us which side is the outside of the monitor.
    int lit = 0, seen = 0;
    for (int y = -4; y <= 4; y++)
      for (int x = -6; x <= 6; x++) {
        double v = im.at(m.project({x / 8., y * aspect / 6.}));
        if (v < 0) continue;
        lit += v > 100;
        seen++;
      }
    Side sides[4]{};
    double extra[4]{};
    int hits = 0;
    double support = 0;
    for (int i = 0; i < 4; i++) {
      for (bool bright : {false, true}) {
        if (bright && 3 * lit < seen) continue;
        light = bright;
        bezel = bright ? 0 : rim[i];
        Side s = findSide(im, m, i, prev, fresh, true);
        if (s.weight < .18 || s.weight <= sides[i].weight) continue;
        sides[i] = s;
        extra[i] = bezel;
      }
      if (sides[i].weight) hits++;
      support += sides[i].weight;
    }
    // Two adjacent edges can describe a small pan from a known pose.
    // Never reacquire from them, or infer motion from parallel lines.
    if (hits < (fresh ? 3 : 2) || support < (fresh ? 1.15 : .82) ||
        !(sides[0].weight || sides[1].weight) ||
        !(sides[2].weight || sides[3].weight)) return 0;
    Pose anchor = m;
    for (int iter = 0; iter < 5; iter++) {
      Eq eq;
      for (int i = 0; i < 4; i++) {
        auto s = sides[i];
        if (!s.weight) continue;
        for (int j = -8; j <= 8; j++) {
          V q = boundary(i, j / 9., extra[i]);
          V p = m.project(q);
          if (p.x < -75 || p.x > W + 75 || p.y < -75 || p.y > H + 75) continue;
          double err = s.normal.dot(s.origin - p);
          m.equation(eq, q, s.normal, err, s.weight);
        }
      }
      m.damp(eq, anchor, .003, .025, .085, 1.4);
      Pose predicted = initial;
      predicted.pan(m.center() - initial.center());
      // Permit roll without shrinking the apparent display. With clipped
      // sides, resist perspective drift towards an interior panel.
      V a = predicted.xAxis().unit(), b = m.xAxis().unit();
      double cs = a.dot(b), sn = a.perp().dot(b);
      for (int i : {2, 4}) {
        V u{predicted.p[i], predicted.p[i + 1]};
        V r = u * cs + u.perp() * sn;
        predicted.p[i] = r.x;
        predicted.p[i + 1] = r.y;
      }
      m.damp(eq, predicted, 0, hits == 2 ? 3 : hits == 3 ? .4 : .035,
             hits == 2 ? 4 : hits == 3 ? 1.6 : .05, 0);
      eq.solve(m.p);
      if (!m.valid(aspect)) return 0;
    }
    // Reject lines that cannot belong to the same physical rectangle.
    for (int i = 0; i < 4; i++) {
      auto s = sides[i];
      if (!s.weight) continue;
      for (double t : {-.65, .65}) {
        V p = m.project(boundary(i, t, extra[i]));
        if (abs(s.normal.dot(s.origin - p)) > 9) return 0;
      }
    }
    return hits;
  }

  void reset() {
    scale = bezel = 0;
    for (double& g : gain) g = 0;
  }

  int track(Gray im, Pose& m, const Pose& prev, bool fresh) {
    if (dots.empty()) return 0;
    int hits = 0;
    if (fresh || !alignDots(im, m, prev, false, hits)) {
      if (!acquire(im, m)) return 0;
      measureBezel(im, m);
      Pose seed = m;
      if (!alignDots(im, m, prev, true, hits)) {
        if (dots.size() < 4 || !alignDots(im, seed, prev, true, hits, false))
          return 0;
        m = seed;
      }
    }
    if (hits < 2) return hits;
    double mass = 0;
    int seen = 0;
    for (const Dot& d : dots) {
      V q = center[d.id];
      if ((m.project(q) - d.p).norm() > 4 || !plausible(m, d)) continue;
      double v = density(m, d);
      if (d.p.x > 14 && d.p.y > 14 && d.p.x < W - 14 && d.p.y < H - 14) {
        mass += v;
        seen++;
        auto& g = gain[d.id];
        g = g ? .94 * g + .06 * v : v;
      }
    }
    if (seen >= 2)
      scale = scale ? .93 * scale + .07 * mass / seen : mass / seen;
    return hits;
  }
};

struct Sample {
  V q;
  int axis, sign, level;
};
struct Tag {
  V q;
  V c[4];
};
#include "DisplayTracker.inc"
#include "PartialBorder.inc"
#include "FixedRows.inc"

struct Surface {
  double aspect, unit;
  Tag tags[10];
  vector<Sample> edges;
  int count = 0;
  // Saturated white cells bloom along the direction of motion. The scene
  // camera exposed for much of the frame interval in the development
  // recordings.
  static constexpr double factor = .38;
  vector<uint8_t> image = vector<uint8_t>(W * H);
  Pose prev, vel, initial;
  DisplayTracker display;
  FixedRows rows;
  bool seeded = false, measuredTop = false;
  double last = -1;
  bool ready = false;
  const bool compact;
  CornerTracker corners;
  Surface(double width, double height, double cell, const uint8_t* bitmap,
          const double* centers, int n)
      : aspect(height / width),
        unit(2 * cell / width),
        count(n),
        display(aspect),
        compact(!bitmap && n == 4),
        corners(aspect, unit) {
    for (double& x : vel.p) x = 0;
    for (int k = 0; k < n; k++) {
      auto& tag = tags[k];
      tag.q = {2 * round(width * centers[k * 2]) / width - 1,
               2 * round(height * centers[k * 2 + 1]) / width - aspect};
      if (compact) {
        corners.center[k] = tag.q;
        continue;
      }
      for (int j = 0; j < 4; j++)
        tag.c[j] =
            tag.q + V{(j == 1 || j == 2) ? 3. : -3., j < 2 ? 3. : -3.} * unit;
      auto bit = [&](int x, int y) {
        return x < 0 || x >= 8 || y < 0 || y >= 8
                   ? 0
                   : int(bitmap[64 * k + 8 * y + x] != 0);
      };
      // Edges are in display-width units, centered at the display midpoint.
      // Level 0 is an exposed outer edge, 1 the code, 2 a narrow inter-tag gap.
      for (int axis = 0; axis < 2; axis++)
        for (int i = 0; i <= 8; i++)
          for (int j = 0; j < 8; j++) {
            int s = axis == 0 ? bit(i, j) - bit(i - 1, j)
                              : bit(j, i) - bit(j, i - 1);
            if (!s) continue;
            V q = tag.q +
                  (axis == 0 ? V{i - 4., j - 3.5} : V{j - 3.5, i - 4.}) * unit;
            int level = (i == 0 || i == 8) ? 0 : 1;
            if (level == 0 && axis == 1 && k != 1 && k != 4 &&
                !((i == 0 && k < 3) || (i == 8 && k >= 3 && k < 6)))
              level = 2;
            edges.push_back({q, axis, s, level});
          }
    }
  }
  void store(const Pose& m, double* out) const {
    V origin = {-1, -aspect};
    double d = m.div(origin);
    V c = m.center();
    V a = (m.xAxis() + c * (m.p[6] / rad)) * (2 / d),
      b = (m.yAxis() + c * (m.p[7] / rad)) * (2 * aspect / d);
    V v = m.project(origin);
    out[0] = a.x / W;
    out[1] = b.x / W;
    out[2] = v.x / W;
    out[3] = a.y / H;
    out[4] = b.y / H;
    out[5] = v.y / H;
    out[6] = 2 * m.p[6] / (rad * d);
    out[7] = 2 * aspect * m.p[7] / (rad * d);
  }
  Pose decode(const double* h) const {
    Pose m;
    double d = 1 + .5 * (h[6] + h[7]);
    double* p = m.p;
    p[0] = W * (h[2] + .5 * (h[0] + h[1])) / d;
    p[1] = H * (h[5] + .5 * (h[3] + h[4])) / d;
    p[2] = (W * h[0] - p[0] * h[6]) / (2 * d);
    p[3] = (H * h[3] - p[1] * h[6]) / (2 * d);
    p[4] = (W * h[1] - p[0] * h[7]) / (2 * aspect * d);
    p[5] = (H * h[4] - p[1] * h[7]) / (2 * aspect * d);
    p[6] = h[6] * rad / (2 * d);
    p[7] = h[7] * rad / (2 * aspect * d);
    return m;
  }
  // Use any unambiguous marker corners to seed a constrained fit. A row or
  // column of markers alone cannot reliably determine all eight coefficients.
  int observe(const double* obs, Pose& m) {
    int k = 0, first = 0;
    for (int i = 0; i < count; i++)
      if (isfinite(obs[i * 8])) {
        k++;
        first = i;
      }
    if (!k) return 0;
    if (!ready) {
      auto p = obs + 8 * first;
      V a{p[2] - p[0], p[3] - p[1]}, b{p[0] - p[6], p[1] - p[7]};
      a = a * (1 / (6 * unit));
      b = b * (1 / (6 * unit));
      m = Pose{{320, 240, a.x, a.y, b.x, b.y, 0, 0}};
    }
    Pose anchor = m;
    V offset{0, 0};
    for (int i = 0; i < count; i++)
      if (isfinite(obs[i * 8]))
        for (int j = 0; j < 4; j++) {
          auto* p = obs + 8 * i + 2 * j;
          offset = offset + V{p[0], p[1]} - m.project(tags[i].c[j]);
        }
    m.move(offset * (1. / (4 * k)));
    for (int t = 0; t < 3; t++) {
      Eq eq;
      m.damp(eq, anchor, .0001, .022, .07, .05);
      for (int i = 0; i < count; i++)
        if (isfinite(obs[i * 8]))
          for (int j = 0; j < 4; j++) {
            auto p = obs + 8 * i + 2 * j;
            auto q = tags[i].c[j];
            V err = V{p[0], p[1]} - m.project(q);
            m.equation(eq, q, {1, 0}, err.x, 1);
            m.equation(eq, q, {0, 1}, err.y, 1);
          }
      eq.solve(m.p);
    }
    return k;
  }
  struct Line {
    V q, u, n;
  };
  Line get(const Sample& e, const Pose& m) const {
    V n = (e.axis == 0 ? m.dy(e.q).perp() * -1 : m.dx(e.q).perp()).unit() *
          e.sign;
    return {e.q, m.project(e.q), n};
  }
  double quality(Gray im, const Pose& m, double width = 5) const {
    double sum = 0, seen = 0;
    for (auto& e : edges)
      if (e.level == 0) {
        auto l = get(e, m);
        double motion = abs(l.n.dot(l.u - prev.project(l.q)));
        if (ready && motion < 90) l.u = l.u - l.n * min(18., motion * factor);
        V v = l.n * width;
        double a = im.at(l.u + v), b = im.at(l.u - v);
        if (min(a, b) < 0) continue;
        seen++;
        sum += clamp((a - b) / 160., -.65, 1.);
      }
    return sum / max(26., seen);
  }

  // A straight bezel or wall seam can explain a column of vertical edges.
  // Also look for transitions across the visible strip before accepting it.
  bool supported(Gray im, const Pose& m) const {
    int up = 0, down = 0;
    for (const auto& e : edges) {
      if (e.axis != 1) continue;
      auto l = get(e, m);
      auto v = l.n * 4.;
      double a = im.at(l.u + v), b = im.at(l.u - v);
      if (min(a, b) < 0 || a - b < 45.) continue;
      if (e.sign > 0)
        up++;
      else
        down++;
      if (up >= 2 && down >= 2) return true;
    }
    return false;
  }
  // Coarse-to-fine point-to-line registration. Compare opposite sides of
  // each expected transition along its projected normal. Ignore illegible
  // interior cells at coarse scales and under strong motion blur.
  void refine(Gray im, Pose& m, const Pose& base, double step,
              const double* obs, double blur) {
    Eq eq;
    int k = step >= 15 ? 7 : (int)ceil(step * 1.85);
    double ds = step >= 15 ? step * .25 : 1.;
    for (auto& e : edges) {
      if (e.level == 1 && step > 6) continue;
      if (e.level == 2 && step > 4) continue;
      auto l = get(e, m);
      if (l.u.x < -30 || l.u.y < -30 || l.u.x > 670 || l.u.y > 510) continue;
      double w = step * .83;
      double motion = blur > 0 ? abs(l.n.dot(l.u - prev.project(l.q))) : 0;
      if (e.level && motion > 16) continue;
      double dil = min(24., blur * motion);
      l.u = l.u - l.n * dil;

      double sum = 0, mass = 0, best = 0;
      double inv = 1 / (step * step);
      for (int j = -k; j <= k; j++) {
        double t = j * ds;
        double a = im.at(l.u + l.n * (t + w)), b = im.at(l.u + l.n * (t - w));
        if (min(a, b) < 0 || a - b < 8) continue;
        double z = (a - b) / (1 + .36 * t * t * inv);
        z *= z;
        best = max(z, best);
        mass += z;
        sum += z * t;
      }
      if (mass < .1) continue;
      double delta = sum / mass;
      double scale = min(1., best / (120 * 120.)) / (1 + delta * delta * inv);
      if (e.level != 0) scale *= .62;
      m.equation(eq, e.q, l.n, delta, scale);
    }
    if (obs && step <= 5) {
      for (int i = 0; i < count; i++)
        if (isfinite(obs[i * 8]))
          for (int j = 0; j < 4; j++) {
            auto p = obs + 8 * i + 2 * j;
            auto q = tags[i].c[j];
            V err = V{p[0], p[1]} - m.project(q);
            double w = 3. / (1 + err.n2() / 36);
            m.equation(eq, q, {1, 0}, err.x, w);
            m.equation(eq, q, {0, 1}, err.y, w);
          }
    }
    m.damp(eq, base, .02, step > 10 ? .8 : .3, step > 10 ? 1.5 : .45,
           step > 10 ? 2 : 1.0);
    eq.solve(m.p);
  }
  // The local optimizer cannot cross a large gap. Try a coarse translation
  // grid using the outside borders, requiring stronger evidence after a loss.
  double seek(Gray im, Pose& m, bool wide) {
    vector<Line> lines;
    int i = 0;
    double width = clamp(m.xAxis().norm() * .055, 10., 24.);
    for (auto& e : edges)
      if (e.level == 0 && i++ % 4 == 2) lines.push_back(get(e, m));
    double best = -1;
    V shift{0, 0};
    int r = wide ? 16 : 6;
    for (int y = -r; y <= r; y++)
      for (int x = -r; x <= r; x++) {
        V t{x * 11., y * 11.};
        double sum = 0, seen = 0;
        for (auto& l : lines) {
          V v = l.n * width;
          double a = im.at(l.u + t + v), b = im.at(l.u + t - v);
          if (min(a, b) < 0) continue;
          seen++;
          sum += clamp((a - b) / 160., -.65, 1.);
        }
        double score = sum / max(wide ? 16. : 9., seen) -
                       t.n2() * (wide ? .000002 : .000011);
        if (score > best) {
          best = score;
          shift = t;
        }
      }
    m.pan(shift);
    return best;
  }
  // One square is too local to extrapolate a screen. A clipped second
  // tag can still show enough of its code to constrain the pose. Require
  // both directions and polarities in both markers before using the fit.
  bool clippedPair(Gray im, const double* obs, Pose& m) {
    if (count != 10 || !m.valid()) return false;
    int first = 0;
    while (first < count && !isfinite(obs[first * 8])) ++first;
    if (first == count) return false;
    V center = tags[first].q;
    double cell = min(m.dx(center).norm(), m.dy(center).norm()) * unit;
    if (!(cell > 8 && cell < 25)) return false;
    auto inside = [&](const Sample& e, int k) {
      V d = e.q - tags[k].q;
      return e.level == 1 && max(abs(d.x), abs(d.y)) < 3.1 * unit;
    };

    // The decoded tag sets scale and roll. Search only for a matching
    // pattern near the boundary, on a different row and column.
    int second = -1;
    V move{};
    double best = 0;
    for (int k = 0; k < count; ++k) {
      V span = tags[k].q - center;
      if (min(abs(span.x), abs(span.y)) < .4) continue;
      V point = m.project(tags[k].q);
      double room = min({point.x, W - point.x, point.y, H - point.y});
      if (room < -4 * cell || room > 5 * cell) continue;
      vector<Line> pattern;
      for (auto& e : edges)
        if (inside(e, k)) pattern.push_back(get(e, m));
      for (int x = -12; x <= 12; ++x)
        for (int y = -12; y <= 12; ++y) {
          V d{x * cell / 3, y * cell / 3};
          double score = 0;
          int visible = 0;
          for (auto& l : pattern) {
            V w = l.n * (cell * .34);
            double a = im.at(l.u + d + w), b = im.at(l.u + d - w);
            if (min(a, b) < 0) continue;
            score += clamp((a - b) / 125., -1., 1.);
            ++visible;
          }
          if (visible < 18) continue;
          score /= sqrt(visible);
          if (score > best) {
            second = k;
            move = d;
            best = score;
          }
        }
    }
    if (second < 0 || best < 2.4) return false;
    Pose base = m;
    for (int it = 0; it < 4; ++it) {
      Eq eq;
      m.damp(eq, base, .0001, .008, .004, 1.);
      for (int k : {first, second})
        for (int j = 0; j < 4; ++j) {
          V x = tags[k].c[j];
          auto p = obs + k * 8 + j * 2;
          V d = (k == first ? V{p[0], p[1]} : base.project(x) + move) -
                m.project(x);
          double weight = k == first ? 3 : .2;
          m.equation(eq, x, {1, 0}, d.x, weight);
          m.equation(eq, x, {0, 1}, d.y, weight);
        }
      eq.solve(m.p);
      if (!m.valid()) return false;
    }
    // The coarse offset is not a measurement. Refit against image
    // gradients and the decoded corners, then verify both codes anew.
    base = m;
    for (double s : {7., 5., 4., 3., 2.8, 2.4}) {
      refine(im, m, base, s, obs, 0);
      if (!m.valid()) return false;
    }
    for (int j = 0; j < 4; ++j) {
      auto p = obs + first * 8 + j * 2;
      if ((m.project(tags[first].c[j]) - V{p[0], p[1]}).norm() > 2.5)
        return false;
    }
    for (int k : {first, second}) {
      int seen = 0, hits = 0, reverse = 0, directions[4]{};
      for (auto& e : edges) {
        if (!inside(e, k)) continue;
        auto l = get(e, m);
        V w = l.n * (cell * .30);
        double a = im.at(l.u + w), b = im.at(l.u - w);
        if (min(a, b) < 0) continue;
        ++seen;
        if (b - a > 60) ++reverse;
        if (a - b > 70) {
          ++hits;
          ++directions[2 * e.axis + (e.sign > 0)];
        }
      }
      if (hits < 30 || hits < .90 * seen || reverse > 1) return false;
      for (int n : directions)
        if (n < 3) return false;
    }
    return true;
  }
  int run(Gray im, double time, const double* obs, const double* orig,
          double* out) {
    double dt = time - last;
    if (dt > 1.4 || dt <= 0) {
      ready = false;
      prev = initial;
      corners.reset();
    }
    bool lost = dt > .15;
    Pose m = prev;
    if (ready && !lost) {
      for (int i = 0; i < 8; i++) {
        double damping = compact ? (i < 2 ? .88 : .53) : (i < 2 ? .82 : .46);
        m.p[i] += vel.p[i] * dt * damping;
      }
    }
    if (!m.valid(compact ? aspect : 0)) m = prev;
    int mode = 0;
    if (count == 0) {
      int hits = display.track(im, m, time, seeded ? &initial : nullptr);
      // A bright panel in a dark room can hide the physical rim. And even
      // with a dark frame, an uncalibrated lens or an unusual bezel can
      // make one of four good sides inconsistent with the rigid fit.
      // Use the independent planar fit only with four current sides.
      if (!hits || (hits < 4 && display.fullOutline())) {
        Pose candidate = hits ? m : ready && !lost ? prev : initial;
        if (corners.outline(im, candidate, prev, initial, display.rim,
                            !ready || lost) == 4 &&
            (!seeded || DisplayTracker::compatible(candidate, initial))) {
          m = candidate;
          hits = 4;
        } else if (!hits) return 0;
      }
      out[8] = hits / 4.;
      mode = 5;
    } else if (compact) {
      int hits = corners.track(im, m, prev, !ready || dt > .23);
      if (!hits) return 0;
      out[8] = hits / 4.;
      mode = 4;
    } else {
      int k = 0;
      if (orig && isfinite(orig[0])) {
        Pose ext = decode(orig);
        if (ext.valid()) {
          for (int i = 0; i < count; i++) k += isfinite(obs[8 * i]);
          if (k >= 4 || !ready) {
            m = ext;
            mode = 1;
          }
        }
      }
      if (!mode) {
        k = observe(obs, m);
        if (!ready && k < 2) {
          if (k != 1 || !clippedPair(im, obs, m)) return 0;
          // Do not promote a cropped-code fit into a prediction prior.
          store(m, out);
          out[8] = quality(im, m, 7.);
          return 2;
        }
        if (!m.valid()) return 0;
        Pose base = m;
        // A small strip of screen makes a broad search prone to selecting
        // the adjacent wall. Refine a well-supported recent prediction first.
        bool seeded = k == 0 && !lost && abs(m.p[0] - 320) > 560 &&
                      quality(im, m, 7.) > .5;
        if (k == 0 && !seeded && seek(im, m, lost) < (lost ? .29 : .02))
          return 0;
        for (double s : {17., 14., 10., 7., 5., 4., 3., 2.8}) {
          if (k && s > 10) continue;
          refine(im, m, base, s, obs, (ready && !lost && k < 3) ? factor : 0);
          if (!m.valid()) return 0;
        }
        mode = k ? 2 : 3;
      }
      double q = quality(im, m, 7.);
      out[8] = q;
      if (mode == 3 && q < (lost ? .42 : .18)) return 0;
      if (mode == 2 && k < 2 && q < .23) return 0;
      if (mode == 3 && abs(m.p[0] - 320) > 560 && !supported(im, m)) return 0;
    }
    if (ready && !lost) {
      for (int i = 0; i < 8; i++)
        vel.p[i] = .18 * vel.p[i] + .82 * clamp((m.p[i] - prev.p[i]) / dt,
                                                i < 2 ? -1300. : -600.,
                                                i < 2 ? 1300. : 600.);
    } else
      for (double& x : vel.p) x = 0;
    ready = true;
    last = time;
    prev = m;
    store(m, out);
    return mode;
  }
};
}  // namespace

void* eb_surface(double width, double height, double cell,
                 const uint8_t* patterns, const double* centers, int count) {
  if (!(width > 0 && height > 0 && cell > 0) || count < 2 ||
      count > EB_MAX_TAGS || (!patterns && count != 4) || !centers)
    return nullptr;
  return new Surface(width, height, cell, patterns, centers, count);
}
void* eb_display(double width, double height, const double* seed,
                 const double* offsets) {
  if (!(width > 0 && height > 0)) return nullptr;
  auto s = new Surface(width, height, 0, nullptr, nullptr, 0);
  if (seed) {
    Pose m = s->decode(seed);
    if (m.valid(s->aspect)) {
      s->initial = m;
      s->seeded = true;
    }
  }
  s->prev = s->initial;
  for (int i = 0; i < 4; i++)
    if (offsets && offsets[i] >= 0 && offsets[i] <= .08)
      s->display.rim[i] = offsets[i];
  // Both upper corners must be outside the scene. A measured rim
  // enables the exterior clip. A dark surround hides that rim and can
  // expose a short intrusion into the bright active area instead.
  bool clipped = s->seeded && s->initial.project({-1., -s->aspect}).x < 0 &&
      s->initial.project({1., -s->aspect}).x > W;
  s->measuredTop = offsets && offsets[0] > 0 && offsets[0] <= .08;
  s->display.clip.enabled = clipped && s->measuredTop;
  s->display.inner.enabled = clipped && (!offsets || offsets[0] < 0);
  return s;
}
void eb_fixed(void* tracker) {
  if (!tracker) return;
  auto& s = *static_cast<Surface*>(tracker);
  if (s.count || !s.seeded) return;
  double h[8];
  s.store(s.initial, h);
  s.rows.start(s.aspect,h);
  s.display.calibratedRim = s.rows.enabled;
  // Border uses display widths. DisplayTracker uses half-widths.
  s.display.clip.seed = s.rows.border.state;
  s.display.clip.seed.t = s.display.clip.seed.t * 2.;
}
void eb_measure_rim(void* tracker, double* offsets) {
  auto& s = *static_cast<Surface*>(tracker);
  for (int i = 0; i < 4; i++)
    offsets[i] = s.corners.rim({s.image.data()}, s.prev, i);
}
int eb_measure_clip(void* tracker, double top, double* dimensions) {
  if (!tracker || !dimensions || !(top > 0 && top <= .08)) return 0;
  auto& s = *static_cast<Surface*>(tracker);
  if (s.compact || !s.count || !s.ready) return 0;
  auto& d = s.display;
  Gray im{s.image.data()};
  // Measure the silhouette above the active area while the tags constrain
  // its physical coordinates. Reject unrelated lines on the page or wall.
  double h[8];
  s.store(s.prev, h);
  Border b{};
  b.aspect = s.aspect;
  if (!b.start(h)) return 0;
  auto& p = b.state;
  p.t = p.t * 2;
  if (!p.valid()) return 0;
  d.rim[0] = top;
  d.scan<W>(im, 0);
  auto& line = d.lines[0][0];
  line = d.fit(0);
  if (d.strength(line) < 10 || line.length() < W * .42 ||
      d.separation(0, line, d.view(p.world(d.along(0, -1))),
                   d.view(p.world(d.along(0, 1)))) > 6)
    return 0;
  auto detail = d.contrastDetail(im, 0);
  if (!detail.valid) return 0;
  V mid = (detail.a + detail.b) * .5;
  double x = mid.x - d.center.x;
  if (x < line.low + 36 || x > line.high - 36) return 0;
  double pos = d.unproject(p, mid);
  double width = d.unproject(p, detail.b) - d.unproject(p, detail.a);
  if (!(abs(pos) < .84 && width > .045 && width < .22)) return 0;
  dimensions[0] = pos;
  dimensions[1] = width;
  return 1;
}
void eb_calibrated_clip(void* tracker, double center, double width) {
  if (!tracker || !(abs(center) < .84 && width > .045 && width < .22)) return;
  auto& s = *static_cast<Surface*>(tracker);
  if (s.count || !s.rows.enabled || !s.seeded || !s.measuredTop) return;
  auto& c = s.display.taggedClip;
  c.seed = s.display.clip.seed;
  c.enabled = c.calibrated = true;
  c.memory.center = center;
  c.memory.width = width;
}
void eb_release(void* tracker) { delete static_cast<Surface*>(tracker); }
int eb_track(void* tracker, const uint8_t* base, int stride, int step,
             int rotated, double time, const double* corners,
             const double* original, double* out) {
  if (!tracker || !base || !corners || !out || !isfinite(time) ||
      (step != 1 && step != 4) || stride < W * step)
    return 0;
  auto& s = *static_cast<Surface*>(tracker);
  if (s.compact) {
    if (step != 4) return 0;
    s.corners.findDots(base, stride, rotated);
  }
  const uint8_t* gray = base;
  if (stride != W || step != 1 || rotated) {
    for (int y = 0; y < H; y++)
      for (int x = 0; x < W; x++) {
        int k = y * W + x;
        s.image[rotated ? W * H - 1 - k : k] = base[y * stride + x * step];
      }
    gray = s.image.data();
  }
  int mode = s.run({gray}, time, corners, original, out);
  if (!s.rows.enabled) return mode;
  // A tagged measurement can survive a turn between the last tag
  // exposure and the first live one. Use it as a search origin for
  // the rows only after two fresh physical observations. A full
  // outline or the original handoff has priority.
  Pose clipped, tagged;
  bool handoff = s.display.trackClip(time, clipped, s.display.clip);
  bool measured = s.display.trackClip(time, tagged, s.display.taggedClip);
  if (!mode && (handoff || measured)) {
    s.store(handoff ? clipped : tagged, out);
    out[8] = .25;
    mode = 5;
  }
  bool outer = mode != 0;
  mode = s.rows.track(gray, time, mode, out);
  // Never replace a physical bezel or a confirmed row of dots.
  if (mode && !outer && !s.rows.applied)
    s.display.alignTop({gray}, time, s.rows.border.state, out);
  if (mode) return mode;
  Pose recovery;
  int edges = s.display.recover({gray}, time, recovery);
  if (!edges) edges = s.display.followLower({gray}, time, recovery);
  if (!edges && s.display.followCorner(time, recovery)) edges = 2;
  if (!edges && s.display.recoverStem({gray}, time, recovery)) edges = 1;
  if (!edges) return 0;
  s.store(recovery, out);
  out[8] = edges * .25;
  return 5;
}
